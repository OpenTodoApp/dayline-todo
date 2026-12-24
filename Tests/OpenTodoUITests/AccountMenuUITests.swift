import XCTest

#if os(iOS)
/// The account menu in the tab bar's layout (`AccountMenuItems`): the same in every tab, the
/// only place that switches servers and workspaces, and Settings itself where there is nothing
/// to switch. The servers Alpha and Beta share every identifier, so only what a row says proves
/// which one is open.
final class AccountMenuUITests: XCTestCase {
    private static let visual: XCUIAccessibilityAuditType = [.contrast, .hitRegion, .dynamicType, .textClipped]
    private static let tabs = ["Inbox", "Today", "Upcoming", "Projects", "Search"]

    override func setUp() {
        continueAfterFailure = false
    }

    /// One server, one workspace: nothing to switch, so nothing about servers shows.
    @MainActor
    func testOneServerOpensSettingsFromEveryTab() throws {
        let app = XCUIApplication.launchWithFixtures()
        try requireTabBar(in: app)
        let account = accountButton(in: app)
        let close = app.buttons["settings-close"].firstMatch
        for tab in Self.tabs {
            selectTab(tab, in: app)
            guard waitForStableControl(account, "\(tab) has the account button", in: app) else { return }
            XCTAssertEqual(account.label, "Account and Settings", tab)
        }
        account.tap()
        waitUntil("The account button opens Settings", in: app) { close.exists }
        XCTAssertFalse(accountMenuItem("account-settings", in: app).exists, "No menu in between")
    }

    /// Two servers: each tab names the open one and has the same menu. The Projects tab has no
    /// second set of those controls.
    @MainActor
    func testEveryTabHasTheSameMenu() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        try requireTabBar(in: app)
        let account = accountButton(in: app)
        for tab in Self.tabs {
            selectTab(tab, in: app)
            guard waitForStableControl(account, "\(tab) has the account button", in: app) else { return }
            XCTAssertEqual(account.label, "Alpha · Personal, account and server", tab)
            if tab == "Projects" {
                capture(app, "Projects with two servers")
                for old in ["server-switcher", "workspace-switcher", "sidebar-edit", "combined-lists"] {
                    XCTAssertFalse(app.buttons[old].exists, "\(old) is in the account menu, not in Projects")
                }
            }
            guard openAccountMenu(in: app) else { return }
            for item in ["server-choice-switch-qa-Beta", "combined-lists", "account-manage-servers"] {
                XCTAssertTrue(accountMenuItem(item, in: app).exists, "\(item) in \(tab)")
            }
            if tab == "Projects" { capture(app, "Account menu with two servers") }
            closeMenu(in: app)
        }
    }

    /// Another workspace opens in the same tab, another server where it was left. The list then
    /// shows that server's own rows.
    @MainActor
    func testSwitchingWorkspaceAndServer() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        try requireTabBar(in: app)
        selectTab("Inbox", in: app)
        guard openAccountMenu(naming: "Alpha", in: app) else { return }
        let team = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Team, 1 in Inbox'")).firstMatch
        guard waitForStableControl(team, "Alpha's Team can be chosen", in: app) else { return }
        team.tap()
        let row = app.descendants(matching: .any)["task-row-team-inbox"].firstMatch
        waitUntil("The Inbox shows Alpha's Team", in: app) { row.exists && row.label.contains("Alpha team only") }
        XCTAssertTrue(app.tabBars.buttons["Inbox"].isSelected)
        XCTAssertEqual(accountButton(in: app).label, "Alpha · Team, account and server")

        guard openAccountMenu(in: app) else { return }
        accountMenuItem("server-choice-switch-qa-Beta", in: app).tap()
        waitUntil("Beta is open", in: app, timeout: 12) { accountButton(in: app).label.hasPrefix("Beta") }
        selectTab("Inbox", in: app)
        guard openAccountMenu(naming: "Beta", in: app) else { return }
        // Now that Beta was open, the menu also knows Alpha's workspaces.
        XCTAssertTrue(app.staticTexts["Alpha · Last known counts"].exists)
        let betaTeam = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Team, 1 in Inbox'")).firstMatch
        guard waitForStableControl(betaTeam, "Beta's Team can be chosen", in: app) else { return }
        betaTeam.tap()
        waitUntil("The Inbox shows Beta's Team", in: app) { row.exists && row.label.contains("Beta team only") }
        XCTAssertTrue(app.tabBars.buttons["Inbox"].isSelected)
        capture(app, "Inbox of Beta's Team")
    }

    /// The lists that name the open server, and the menu, pass the system's audit.
    @MainActor
    func testAccessibilityAudit() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        try requireTabBar(in: app)
        guard waitForStableControl(accountButton(in: app), "Today has the account button", in: app) else { return }
        try audit(app, "Today with two servers", for: .sufficientElementDescription)
        try audit(app, "Today with two servers", for: Self.visual, outcome: .reported)
        guard openAccountMenu(in: app) else { return }
        try audit(app, "Account menu", for: .sufficientElementDescription)
    }

    @MainActor
    func testManageServersOpensAccountAndServer() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture"])
        try requireTabBar(in: app)
        guard openAccountMenu(in: app) else { return }
        accountMenuItem("account-manage-servers", in: app).tap()
        let page = app.navigationBars["Account & Server"].firstMatch
        waitUntil("Account & Server opens", in: app) { page.exists }
        capture(app, "Manage Servers")
        page.buttons.firstMatch.tap()
        waitUntil("Settings is below it", in: app) { app.buttons["settings-page-appearance"].exists }
    }

    /// The rows around the projects are the user's choice with a single server too. The
    /// projects themselves can't be hidden here, and keep their progress.
    @MainActor
    func testCustomizingTheProjectsTabWithOneServer() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--enrol-server"])
        try requireTabBar(in: app)
        selectTab("Projects", in: app)
        let filters = app.descendants(matching: .any)["projects-filters"].firstMatch
        let launch = app.descendants(matching: .any)["project-row-launch"].firstMatch
        waitUntil("Projects lists Filters and Launch", in: app) { filters.exists && launch.exists }
        setSidebarRow("filters", in: app)
        waitUntil("Filters is hidden, the project stays", in: app) { !filters.exists && launch.exists }
        capture(app, "Projects without Filters")
        setSidebarRow("filters", in: app)
        waitUntil("Filters is back", in: app) { filters.exists && launch.exists }
    }

    /// At the largest text size the open server and workspace stand above the list in whole
    /// words, and every item of the menu can be reached.
    @MainActor
    func testGermanAtTheLargestTextSize() throws {
        let app = XCUIApplication.launchWithFixtures(
            defaults: [
                "AppleLanguages": "(de)", "AppleLocale": "de_DE",
                "UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL",
            ],
            flags: ["--switching-fixture", "--two-workspaces"])
        try requireTabBar(in: app)
        let place = app.staticTexts["account-place"].firstMatch
        waitUntil("Heute names the open server", in: app, timeout: 12) { place.exists }
        XCTAssertEqual(place.label, "Alpha · Persönlich")
        capture(app, "Heute at AX5")
        guard openAccountMenu(in: app) else { return }
        capture(app, "Account menu at AX5")
        let settings = accountMenuItem("account-settings", in: app)
        guard reachAccountMenuItem(settings, "Einstellungen", in: app) else { return }
        capture(app, "End of the account menu at AX5")
        settings.tap()
        waitUntil("Einstellungen opens", in: app) { app.buttons["settings-close"].exists }
    }

    /// iOS puts an open menu back at its first item when it makes its rows again.
    @MainActor
    func testOpenMenuKeepsItsPlaceWhenACountChanges() throws {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"],
            flags: ["--switching-fixture", "--two-workspaces", "--growing-alpha-inbox"])
        try requireTabBar(in: app)
        checkOpenAccountMenuKeepsItsPlace(in: app)
    }

    // MARK: - Helpers

    @MainActor
    private func requireTabBar(in app: XCUIApplication) throws {
        guard app.tabBars.firstMatch.waitForPresence(timeout: 12) else {
            throw XCTSkip("The sidebar's layout is on screen; WideSidebarUITests covers it")
        }
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        guard waitForStableControl(tab, "The \(name) tab can be tapped", in: app) else { return }
        tab.tap()
    }

    /// Projects › Edit › Customize Entries: flips the row's switch.
    @MainActor
    private func setSidebarRow(_ row: String, in app: XCUIApplication) {
        let edit = app.descendants(matching: .any)["projects-edit"].firstMatch
        guard waitForStableControl(edit, "Edit can be tapped", in: app) else { return }
        edit.tap()
        let customize = app.buttons["sidebar-customize"].firstMatch
        guard waitForStableControl(customize, "Edit offers to customize the entries", in: app) else { return }
        XCTAssertEqual(customize.label, "Customize Entries…")
        customize.tap()
        flipEditorSwitch("sidebar-editor-row-\(row)", in: app)
        capture(app, "Customize Entries")
        XCTAssertFalse(app.switches["sidebar-editor-row-today"].exists, "The Projects tab has no Today row")
        let done = app.buttons["sidebar-editor-done"].firstMatch
        done.tap()
        waitUntil("The editor closes", in: app) { !done.exists }
        guard waitForStableControl(edit, "Edit can be ended", in: app) else { return }
        edit.tap()
        waitUntil("Edit ends", in: app) { !customize.exists }
    }

    /// A tap outside a menu closes it.
    @MainActor
    private func closeMenu(in app: XCUIApplication) {
        let settings = accountMenuItem("account-settings", in: app)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).tap()
        waitUntil("The menu closes", in: app) { !settings.exists }
    }

    @MainActor
    private func capture(_ app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
#endif
