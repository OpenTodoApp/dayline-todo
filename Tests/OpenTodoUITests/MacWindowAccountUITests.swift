#if os(macOS)
import XCTest

/// Two real Mac windows and two servers (issue #54). Alpha and Beta have the same project
/// "Launch" and the same task in it; only the task's title says which server it is from
/// (`SwitchingFixture`). One server is open at a time, in every window. So a switch in one window
/// changes the server under the other, which must not open the matching project or task.
///
/// The launch keeps the app's own restoration on (`resetsNavigation: false`): with the reset, a
/// window shows Today after every switch whatever it had stored, and these tests would prove
/// nothing. It still opens one fresh window.
///
/// Nothing leaves the app: no URL is opened, and there is no relaunch. `MacWindowLinkTests` and
/// `MacAccountChangeRoutingTests` cover links, `MacWindowRestorationTests` covers stored windows.
final class MacWindowAccountUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Alpha's task is open in the first window when the second switches to Beta, and the other
    /// way round. Each time the window that didn't ask goes to Today with nothing selected, and
    /// commands reach only the window brought to the front.
    @MainActor
    func testSwitchingInOneWindowNeverOpensTheMatchingTaskInTheOther() {
        let app = launch()
        let first = newWindow(in: app)
        openLaunch(on: "Alpha", in: first, of: app)
        selectTask("Alpha only", in: first, of: app)

        app.pressKey("n", modifierFlags: [.command, .shift])  // File › New Window
        let second = newWindow(besides: [first], in: app)
        openLaunch(on: "Beta", in: second, of: app)
        waitForToday(in: first, of: app)
        selectTask("Beta only", in: second, of: app)
        assertTaskMenu(isEnabled: true, "The task selected in the second window", in: app)

        bringToFront(first, showing: "Today", of: app)
        assertTaskMenu(isEnabled: false, "The first window selected nothing on Beta", in: app)
        app.pressKey("1", modifierFlags: .command)  // View › Inbox
        waitUntil("⌘1 changes the window in front only", in: app) {
            first.title.hasPrefix("Inbox") && second.title.hasPrefix("Launch")
        }
        waitForValue("Beta only", of: element("task-title-field", in: second), "The second window kept its task")

        openLaunch(on: "Alpha", in: first, of: app)
        waitForToday(in: second, of: app)
        bringToFront(second, showing: "Today", of: app)
        assertTaskMenu(isEnabled: false, "The second window selected nothing on Alpha", in: app)
        assertShowsNoTask(second)
        XCTAssertTrue(element("task-row-one", in: first).label.contains("Alpha only"))
    }

    /// The window that had Alpha's task open is closed while Beta is open. A window opened after
    /// it starts on Today, and later takes Alpha without opening it in the window beside it.
    @MainActor
    func testReopenedWindowTakesNothingFromTheClosedOne() {
        let app = launch()
        let first = newWindow(in: app)
        openLaunch(on: "Alpha", in: first, of: app)
        selectTask("Alpha only", in: first, of: app)

        app.pressKey("n", modifierFlags: [.command, .shift])  // File › New Window
        let second = newWindow(besides: [first], in: app)
        openLaunch(on: "Beta", in: second, of: app)
        waitForToday(in: first, of: app)
        selectTask("Beta only", in: second, of: app)

        bringToFront(first, showing: "Today", of: app)
        first.buttons[XCUIIdentifierCloseWindow].firstMatch.click()
        waitUntil("Only the second window is left", in: app) { app.windows.count == 1 && second.exists }

        app.pressKey("n", modifierFlags: [.command, .shift])
        let reopened = newWindow(besides: [second], in: app)
        waitForToday(in: reopened, of: app)
        waitForValue("Beta only", of: element("task-title-field", in: second), "The second window kept its task")

        openLaunch(on: "Alpha", in: reopened, of: app)
        waitForToday(in: second, of: app)
        XCTAssertTrue(element("task-row-one", in: reopened).label.contains("Alpha only"))
    }

    /// A task of the server that is not open, picked in Combined Lists, waits for the switch.
    /// Only the window that asked opens it.
    @MainActor
    func testTaskPickedOnAnotherServerOpensOnlyInItsWindow() {
        let app = launch(flags: ["--two-workspaces"])
        let first = newWindow(in: app)
        openLaunch(on: "Beta", in: first, of: app)
        selectTask("Beta only", in: first, of: app)

        app.pressKey("n", modifierFlags: [.command, .shift])  // File › New Window
        let second = newWindow(besides: [first], in: app)
        app.menuBars.menuBarItems["View"].click()
        let combined = app.menuItems["Combined Lists"].firstMatch
        XCTAssertTrue(combined.waitForExistence(timeout: 5))
        combined.click()
        let picked = element("combined-task-account:switch-qa-Alpha-team-inbox", in: second)
        waitUntil("Combined Lists has Alpha's task while Beta is open", in: app) { picked.exists }
        picked.click()

        let row = element("task-row-team-inbox", in: second)
        waitUntil("The window that asked shows Alpha's task in its list", in: app) {
            row.exists && row.label.contains("Alpha team only")
        }
        waitForValue("Alpha team only", of: element("task-title-field", in: second), "And opened it")
        waitForToday(in: first, of: app)
        XCTAssertFalse(element("task-row-team-inbox", in: first).exists)
    }

    // MARK: - Steps

    /// Both servers start on Today, whatever start page this Mac has stored for them.
    @MainActor
    private func launch(
        flags: [String] = [], file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIApplication {
        .launchMac(
            defaults: [
                "OpenTodoResetQuickAddDraft": "YES",
                "startPage.account:switch-qa-Alpha": "today",
                "startPage.account:switch-qa-Beta": "today",
            ],
            flags: ["--switching-fixture"] + flags, resetsNavigation: false, file: file, line: line)
    }

    /// The one main window that is not in `known`, once its sidebar has loaded. The windows'
    /// identifiers are SwiftUI's own. They only have to differ.
    @MainActor
    private func newWindow(
        besides known: [XCUIElement] = [], in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIElement {
        let taken = known.map { $0.identifier }
        var identifier = ""
        waitUntil("A window with an identifier of its own opens", in: app, file: file, line: line) {
            let open = app.windows.allElementsBoundByIndex.map { $0.identifier }
            guard open.count == known.count + 1 else { return false }
            identifier = open.first { !$0.isEmpty && !taken.contains($0) } ?? ""
            return !identifier.isEmpty
        }
        let window = app.windows.matching(identifier: identifier).firstMatch
        waitUntil("The window's sidebar lists the projects", in: app, file: file, line: line) {
            hasLoadedProjects(window)
        }
        return window
    }

    /// Window › the window on `list`. Only one open window shows that list whenever this is used.
    /// The menu and XCTest can add the subtitle to the title in different ways, so only the
    /// list's name is compared.
    @MainActor
    private func bringToFront(
        _ window: XCUIElement, showing list: String, of app: XCUIApplication, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertTrue(window.title.hasPrefix(list), "The window shows \(list): \(window.title)", file: file, line: line)
        let menu = app.menuBars.menuBarItems["Window"]
        menu.click()
        let items = menu.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", list))
        XCTAssertTrue(
            items.firstMatch.waitForExistence(timeout: 5), "The Window menu lists \(list)", file: file, line: line)
        XCTAssertEqual(items.count, 1, "\(list) names one window", file: file, line: line)
        items.firstMatch.click()
    }

    /// View › Favorites › Launch of `server`, in `window`, which has to be in front.
    @MainActor
    private func openLaunch(
        on server: String, in window: XCUIElement, of app: XCUIApplication, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        app.menuBars.menuBarItems["View"].click()
        let favorites = app.menuItems["Favorites"].firstMatch
        XCTAssertTrue(favorites.waitForExistence(timeout: 5), file: file, line: line)
        favorites.hover()
        let item = app.menuItems["Launch · " + server].firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), file: file, line: line)
        item.click()
        let row = element("task-row-one", in: window)
        waitUntil("The window that asked shows Launch on \(server)", in: app, file: file, line: line) {
            window.title.hasPrefix("Launch") && row.exists && row.label.contains(server + " only")
        }
    }

    /// Clicks the task in Launch, in the window in front, and waits for it in the inspector.
    @MainActor
    private func selectTask(
        _ title: String, in window: XCUIElement, of app: XCUIApplication, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let row = element("task-row-one", in: window)
        if !row.isHittable { moveClearOfSystemAlert(window, in: app, file: file, line: line) }
        row.click()
        waitForValue(
            title, of: element("task-title-field", in: window), "The inspector shows the task", file: file, line: line)
    }

    // MARK: - Checks

    /// The window left its project and task and is on Today. Ask only once the window that
    /// switched shows the new server: from then on every window is made on it. A project the
    /// window had stored would open as soon as the projects have loaded, so they are read first.
    @MainActor
    private func waitForToday(
        in window: XCUIElement, of app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        waitUntil("The window is on Today without a task", in: app, file: file, line: line) {
            hasLoadedProjects(window) && window.title.hasPrefix("Today")
                && !element("task-row-one", in: window).exists && !element("task-title-field", in: window).exists
        }
    }

    @MainActor
    private func assertShowsNoTask(_ window: XCUIElement, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(window.title.hasPrefix("Today"), "Still on Today: \(window.title)", file: file, line: line)
        XCTAssertFalse(element("task-row-one", in: window).exists, "No row of Launch", file: file, line: line)
        XCTAssertFalse(element("task-title-field", in: window).exists, "No task open", file: file, line: line)
    }

    /// Whether Task › Move to Project… acts on a task in the window in front.
    @MainActor
    private func assertTaskMenu(
        isEnabled: Bool, _ message: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let menu = app.menuBars.menuBarItems["Task"]
        menu.click()
        let move = menu.menuItems["Move to Project…"].firstMatch
        XCTAssertTrue(move.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertEqual(move.isEnabled, isEnabled, message, file: file, line: line)
        app.pressKey(.escape, modifierFlags: [])
    }

    /// Launch is in the sidebar, or the sidebar says that the open workspace has no projects.
    /// While they load it says nothing.
    @MainActor
    private func hasLoadedProjects(_ window: XCUIElement) -> Bool {
        element("sidebar-project:launch", in: window).exists || window.staticTexts["No projects"].firstMatch.exists
    }

    @MainActor
    private func element(_ identifier: String, in window: XCUIElement) -> XCUIElement {
        window.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
