#if os(macOS)
import XCTest

/// Another server is opened while the Mac's Quick Entry is still saving a task (issue #59), in
/// English.
///
/// The app runs on the regular picker's sample servers, Alpha and Beta (`SwitchingFixture`).
/// Alpha's first new task is held before it is stored, until the test says how the save ends. The
/// panel offers no other server meanwhile, but the window behind it does. The switch closes the
/// panel. Its text may reach Alpha only, once, however and whenever the save ends.
///
/// Nothing here waits for a time to pass: the app says when the save is held and when it has
/// ended. QuickEntryAccountChangeTests cover the panel below the app,
/// MacQuickEntryRecoveryUITests the end of the app during a save.
final class MacQuickEntryAccountSwitchUITests: XCTestCase {
    /// `SwitchingFixture.saveHeldNotification`, which this target can't import.
    private static let saveHeldNotification = "dayline.fixture.alpha-save-held"
    /// `SwitchingFixture.heldSaveEndedNotification`.
    private static let saveEndedNotification = "dayline.fixture.alpha-save-ended"

    /// How the held save ends: the notifications `SwitchingFixture` waits for.
    private enum Ending: String {
        case stored = "dayline.fixture.store-alpha-save"
        case failed = "dayline.fixture.fail-alpha-save"
    }

    override func setUp() {
        continueAfterFailure = false
    }

    /// The task is stored only after Beta has opened and got a task of its own.
    @MainActor
    func testSaveThatEndsAfterTheSwitchStaysOnItsServer() {
        let app = launch()
        let line = "Water the plants"
        let other = "Sweep the balcony"
        holdSave(of: line, in: app)
        openBetaDuringSave(in: app)
        saveFromEmptyForm(other, in: app)
        endSave(.stored)

        openLaunch(on: "Alpha", in: app)
        showInbox(with: line, in: app)
        checkFormIsEmpty(in: app)
        openLaunch(on: "Beta", in: app)
        showInbox(with: other, in: app)
        checkFormIsEmpty(in: app)
    }

    /// Back on Alpha the save still runs, so the text is offered and added again. Both saves are
    /// of one task.
    @MainActor
    func testRetryBeforeTheSaveEndsAddsOneTask() {
        let app = launch()
        let line = "Water the plants"
        holdSave(of: line, in: app)
        openBetaDuringSave(in: app)
        checkFormIsEmpty(in: app)

        openLaunch(on: "Alpha", in: app)
        showInbox(with: nil, in: app)
        saveKeptText(line, in: app)
        showInbox(with: line, in: app)
        endSave(.stored)

        // Every list is made anew after a switch.
        openLaunch(on: "Beta", in: app)
        showInbox(with: nil, in: app)
        openLaunch(on: "Alpha", in: app)
        showInbox(with: line, in: app)
        checkFormIsEmpty(in: app)
    }

    /// The save fails while Beta is open. The text waits on Alpha, with what was typed during the
    /// save.
    @MainActor
    func testTextOfASaveThatFailsAfterTheSwitchIsAddedOnceOnItsServer() {
        let app = launch()
        let line = "Water the plants"
        let extended = line + " and the herbs"
        let title = holdSave(of: line, in: app)
        app.typeText(" and the herbs")
        waitForValue(extended, of: title, "The title can be edited during the save")
        openBetaDuringSave(in: app)
        endSave(.failed)
        checkFormIsEmpty(in: app)
        showInbox(with: nil, in: app)

        openLaunch(on: "Alpha", in: app)
        showInbox(with: nil, in: app)
        saveKeptText(extended, in: app)
        openLaunch(on: "Beta", in: app)
        showInbox(with: nil, in: app)
        openLaunch(on: "Alpha", in: app)
        showInbox(with: extended, in: app)
        checkFormIsEmpty(in: app)
    }

    // MARK: The held save

    /// Both servers start on Today, as in `MacWindowAccountUITests`. The drafts are in a folder of
    /// this launch, so none is left behind.
    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication.launchMac(
            defaults: [
                "startPage.account:switch-qa-Alpha": "today",
                "startPage.account:switch-qa-Beta": "today",
            ],
            flags: ["--switching-fixture", "--hold-alpha-save"], resetsNavigation: false)
        openLaunch(on: "Alpha", in: app)
        return app
    }

    /// Adds `line` to Alpha's Inbox and returns the title field while the save is held.
    @MainActor
    @discardableResult
    private func holdSave(of line: String, in app: XCUIApplication) -> XCUIElement {
        let title = openQuickEntry(in: app)
        app.typeText(line)
        waitForValue(line, of: title)
        // Listens before Return: the notification is posted once.
        let held = XCTDarwinNotificationExpectation(notificationName: Self.saveHeldNotification)
        app.pressKey(.return, modifierFlags: [])
        XCTAssertEqual(XCTWaiter.wait(for: [held], timeout: UIWait.timeout), .completed, "The save is held")
        XCTAssertTrue(title.exists, "The panel stays open during the save")
        XCTAssertFalse(app.buttons["quick-add-cancel"].firstMatch.isEnabled, "The save still runs")
        return title
    }

    /// Opens Beta from the menu bar while the panel is saving. The menu bar changes the server only
    /// with the window in front (`MacSelectionKeys`), so the window is chosen first. The panel
    /// floats above it and stays open.
    @MainActor
    private func openBetaDuringSave(in app: XCUIApplication) {
        let panel = element("quick-entry", in: app)
        let destination = element("capture-destination", in: app)
        waitUntil("The panel itself offers no other server during the save", in: app) {
            destination.exists && !destination.isEnabled
        }

        // XCUITest can take the panel for a dialog in the way and click one of its buttons
        // (`pressKey` in MacLaunch.swift). It is meant to stay.
        let monitor = addUIInterruptionMonitor(withDescription: "Quick Entry stays open") { element in
            element.identifier == "quick-entry"
        }
        let menu = app.menuBars.menuBarItems["Window"]
        menu.click()
        let window = menu.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "Launch")).firstMatch
        waitUntil("The Window menu lists the window", in: app) { window.exists }
        window.click()
        XCTAssertTrue(panel.exists, "The save still runs in the open panel")
        openLaunch(on: "Beta", in: app)
        removeUIInterruptionMonitor(monitor)
        waitUntil("The panel closes with its server", in: app) { !panel.exists }
    }

    /// Ends the held save, and returns once Alpha has stored the task or refused to.
    @MainActor
    private func endSave(_ ending: Ending) {
        // Listens before asking: the answer is posted once.
        let ended = XCTDarwinNotificationExpectation(notificationName: Self.saveEndedNotification)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(ending.rawValue as CFString), nil, nil, true)
        XCTAssertEqual(XCTWaiter.wait(for: [ended], timeout: UIWait.timeout), .completed, "The save has ended")
    }

    // MARK: Quick Entry

    /// Quick Entry offers `line` again, and Return adds it.
    @MainActor
    private func saveKeptText(_ line: String, in app: XCUIApplication) {
        waitForValue(line, of: openQuickEntry(in: app), "The text waited on its server")
        app.pressKey(.return, modifierFlags: [])
        waitUntilPanelCloses(in: app)
    }

    @MainActor
    private func saveFromEmptyForm(_ line: String, in app: XCUIApplication) {
        let title = openQuickEntry(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "No text came along")
        app.typeText(line)
        waitForValue(line, of: title)
        app.pressKey(.return, modifierFlags: [])
        waitUntilPanelCloses(in: app)
    }

    /// Quick Entry opens without text, so Esc closes it without asking.
    @MainActor
    private func checkFormIsEmpty(in app: XCUIApplication) {
        _ = openQuickEntry(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "Nothing is offered here")
        app.pressKey(.escape, modifierFlags: [])
        waitUntilPanelCloses(in: app)
    }

    /// Chooses File › Quick Entry and returns the title field once it has the keyboard focus.
    @MainActor
    private func openQuickEntry(in app: XCUIApplication) -> XCUIElement {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Quick Entry"]
        waitUntil("The File menu has Quick Entry", in: app) { item.exists }
        item.click()

        let panel = element("quick-entry", in: app)
        waitUntil("File › Quick Entry opens the panel", in: app) { panel.exists }
        moveClearOfSystemAlert(panel, in: app)
        let title = panel.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        waitUntil("The title has the keyboard focus", in: app) {
            title.exists && (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        return title
    }

    @MainActor
    private func waitUntilPanelCloses(in app: XCUIApplication) {
        let panel = element("quick-entry", in: app)
        waitUntil("The panel closes", in: app) { !panel.exists }
    }

    // MARK: Servers and lists

    /// View › Favorites › Launch of `server`. Both servers have the same project and task IDs, so
    /// the task's title says which of them is open.
    @MainActor
    private func openLaunch(on server: String, in app: XCUIApplication) {
        app.menuBars.menuBarItems["View"].click()
        let favorites = app.menuItems["Favorites"].firstMatch
        waitUntil("The View menu has Favorites", in: app) { favorites.exists }
        favorites.hover()
        let item = app.menuItems["Launch · " + server].firstMatch
        waitUntil("Favorites lists Launch on \(server)", in: app) { item.exists }
        item.click()
        let row = element("task-row-one", in: app)
        waitUntil("Launch on \(server) opens", in: app) { row.exists && row.label.contains(server + " only") }
    }

    /// Opens the Inbox of the open server. It has `title` once and nothing else, or without a
    /// `title` says that it is empty: a list that still loads shows no rows either.
    @MainActor
    private func showInbox(with title: String?, in app: XCUIApplication) {
        app.pressKey("1", modifierFlags: .command)  // View › Inbox
        let window = app.windows.firstMatch
        var rows: [String: [String]] = [:]
        waitUntil("The Inbox has only \(title ?? "its empty state"), last read: \(rows)", in: app) {
            guard window.title.hasPrefix("Inbox"), let tree = try? window.snapshot() else { return false }
            let shown = nodes(in: tree)
            // A row and what is in it can share the identifier: one row, however many elements.
            rows = Dictionary(grouping: shown.filter { $0.identifier.hasPrefix("task-row-") }, by: { $0.identifier })
                .mapValues { row in row.map { $0.label } }
            guard let title else {
                return rows.isEmpty && shown.contains { $0.identifier == "empty-state-add-task" }
            }
            return rows.count == 1 && rows.values.joined().contains { $0.hasPrefix(title) }
        }
    }

    /// `node` and everything in it.
    @MainActor
    private func nodes(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [node] + node.children.flatMap { nodes(in: $0) }
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
