import XCTest

#if os(iOS)
/// The account in the regular-width layout (`AccountSidebarHeader`): by name above the
/// sidebar's lists, in the list's bar while the sidebar is hidden, never in both.
///
/// Part of `WideSidebarUITests`, because CI runs that class on the iPads.
extension WideSidebarUITests {
    /// The header, the Inbox, the other lists, the favorites, the projects: nothing about
    /// servers between the lists.
    @MainActor
    func testAccountHeaderStandsAboveTheLists() throws {
        let app = try launchAccounts(flags: ["--switching-fixture", "--two-workspaces"])
        let account = accountButton(in: app)
        XCTAssertEqual(account.label, "Alpha · Personal, account and server")
        XCTAssertEqual(accounts(in: app), 1, "The list's bar has no second account button")
        let named = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Alpha'"))
        XCTAssertEqual(named.count, 1, "The header is one control for VoiceOver")
        let order = [
            account, element("wide-sidebar-inbox", in: app), element("wide-sidebar-today", in: app),
            element("wide-sidebar-search", in: app), element("server-favorite-account:switch-qa-Beta-launch", in: app),
            element("wide-sidebar-projects", in: app),
        ]
        waitUntil("The sidebar has its rows", in: app) { order.allSatisfy(\.exists) }
        capture(app, "Sidebar with two servers")
        for (upper, lower) in zip(order, order.dropFirst()) {
            XCTAssertLessThan(upper.frame.midY, lower.frame.midY, "\(upper) is above \(lower)")
        }
        for old in ["server-switcher", "sidebar-edit", "combined-lists"] {
            XCTAssertFalse(app.buttons[old].exists, "\(old) is in the account menu")
        }
    }

    /// The header and the rows below it, and the sidebar's editor, pass the system's audit.
    @MainActor
    func testAccountHeaderPassesTheAudit() throws {
        let app = try launchAccounts(flags: ["--switching-fixture", "--two-workspaces"])
        let visual: XCUIAccessibilityAuditType = [.contrast, .hitRegion, .dynamicType, .textClipped]
        try audit(app, "Sidebar with two servers", for: .sufficientElementDescription)
        try audit(app, "Sidebar with two servers", for: visual, outcome: .reported)
        openEditor(in: app)
        try audit(app, "Customize Sidebar", for: .sufficientElementDescription)
        try audit(app, "Customize Sidebar", for: visual, outcome: .reported)
    }

    @MainActor
    func testAccountHeaderSwitchesServerAndWorkspace() throws {
        let app = try launchAccounts(flags: ["--switching-fixture", "--two-workspaces"])
        element("wide-sidebar-inbox", in: app).tap()
        guard openAccountMenu(naming: "Alpha", in: app) else { return }
        // An open iPhone Duo has the sidebar too, but a single window.
        XCTAssertEqual(
            app.descendants(matching: .any)["Switching changes all windows."].exists,
            UIDevice.current.userInterfaceIdiom == .pad)
        capture(app, "Account menu of the sidebar")
        accountMenuItem("server-choice-switch-qa-Beta", in: app).tap()
        waitUntil("Beta is open", in: app, timeout: 12) { accountButton(in: app).label.hasPrefix("Beta") }
        element("wide-sidebar-inbox", in: app).tap()
        guard openAccountMenu(naming: "Beta", in: app) else { return }
        let team = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Team, 1 in Inbox'")).firstMatch
        guard waitForStableControl(team, "Beta's Team can be chosen", in: app) else { return }
        team.tap()
        let row = element("task-row-team-inbox", in: app)
        waitUntil("The Inbox shows Beta's Team", in: app) { row.exists && row.label.contains("Beta team only") }
        XCTAssertTrue(element("wide-sidebar-inbox", in: app).isSelected)
        XCTAssertEqual(accountButton(in: app).label, "Beta · Team, account and server")
    }

    /// Hidden, the sidebar takes its header with it: the account and the open server's name
    /// move to the list.
    @MainActor
    func testAccountMovesToTheListWhileTheSidebarIsHidden() throws {
        let app = try launchAccounts(flags: ["--switching-fixture", "--two-workspaces"])
        let place = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Alpha · Personal'")).firstMatch
        XCTAssertFalse(place.exists, "The header has the name, so the list doesn't repeat it")
        guard hideSidebar(in: app) else { return }
        waitUntil("The list names the server", in: app) { place.exists }
        capture(app, "Sidebar hidden")
        XCTAssertTrue(app.navigationBars.buttons["account-button"].firstMatch.exists)
        guard openAccountMenu(in: app) else { return }
        XCTAssertTrue(accountMenuItem("combined-lists", in: app).exists)
    }

    /// The menu of the sidebar's header.
    @MainActor
    func testOpenAccountMenuKeepsItsPlaceWhenACountChanges() throws {
        checkOpenAccountMenuKeepsItsPlace(in: try launchGrowingInbox())
    }

    /// The menu in the list's bar, which replaces the header's.
    @MainActor
    func testOpenAccountMenuKeepsItsPlaceWhileTheSidebarIsHidden() throws {
        let app = try launchGrowingInbox()
        guard hideSidebar(in: app) else { return }
        checkOpenAccountMenuKeepsItsPlace(in: app)
    }

    /// Combined Lists as a row, for the user who wants it there, and the lists' order. Both
    /// come from Customize Sidebar.
    @MainActor
    func testCustomizeSidebarFromARow() throws {
        let app = try launchAccounts(flags: ["--switching-fixture"])
        let combined = element("wide-sidebar-combined", in: app)
        let reporting = element("wide-sidebar-reporting", in: app)
        XCTAssertTrue(reporting.exists)
        XCTAssertFalse(combined.exists)
        openEditor(in: app)
        flipEditorSwitch("sidebar-editor-row-reporting", in: app)
        flipEditorSwitch("sidebar-editor-combined-lists", in: app)
        capture(app, "Customize Sidebar")
        closeEditor(in: app)
        waitUntil("Combined Lists is a row, Reporting is not", in: app) { combined.exists && !reporting.exists }
        capture(app, "Customized sidebar")
        combined.tap()
        waitUntil("The row opens Combined Lists", in: app) { app.buttons["combined-new"].exists }
    }

    /// Hiding the projects hides the archived ones too, which have no switch of their own, and
    /// not the labels. The Inbox can't be hidden, so its menu always leads back.
    @MainActor
    func testArchivedGoesAndComesBackWithTheProjects() throws {
        let app = try launchAccounts(flags: ["--switching-fixture"])
        let projects = element("wide-sidebar-projects", in: app)
        let archived = element("wide-group-archived", in: app)
        let labels = element("wide-group-labels", in: app)
        waitUntil("The projects, labels and archived projects are listed", in: app) {
            projects.exists && labels.exists && archived.exists
        }
        openEditor(in: app)
        flipEditorSwitch("sidebar-editor-row-projects", in: app)
        closeEditor(in: app)
        waitUntil("Archived went with the projects", in: app) { !projects.exists && !archived.exists }
        XCTAssertTrue(labels.exists, "The labels stay")
        capture(app, "Sidebar without projects")
        openEditor(from: "wide-sidebar-inbox", in: app)
        flipEditorSwitch("sidebar-editor-row-projects", in: app)
        closeEditor(in: app)
        waitUntil("Archived came back with the projects", in: app) { projects.exists && archived.exists }
    }

    // MARK: - Helpers

    @MainActor
    private func launchAccounts(flags: [String]) throws -> XCUIApplication {
        let app = XCUIApplication.launchWithFixtures(flags: flags)
        try requireWideSidebar(element("wide-sidebar-inbox", in: app))
        return app
    }

    /// At a text size at which the account menu scrolls; see `checkOpenAccountMenuKeepsItsPlace`.
    @MainActor
    private func launchGrowingInbox() throws -> XCUIApplication {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"],
            flags: ["--switching-fixture", "--two-workspaces", "--growing-alpha-inbox"])
        try requireWideSidebar(element("wide-sidebar-inbox", in: app))
        return app
    }

    @MainActor
    private func hideSidebar(in app: XCUIApplication) -> Bool {
        let labels = ["Show Sidebar", "Hide Sidebar", "Toggle Sidebar"]
        let toggle = app.buttons.matching(
            NSPredicate(format: "identifier == 'ToggleSidebar' OR label IN %@", labels)
        ).firstMatch
        guard waitForStableControl(toggle, "The sidebar can be hidden", in: app) else { return false }
        toggle.tap()
        let inbox = element("wide-sidebar-inbox", in: app)
        return waitUntil("The sidebar is hidden", in: app) { !(inbox.exists && inbox.isHittable) }
    }

    @MainActor
    private func openEditor(from row: String = "wide-sidebar-today", in app: XCUIApplication) {
        element(row, in: app).press(forDuration: 1.1)
        let customize = app.buttons["Customize Sidebar…"].firstMatch
        guard waitForStableControl(customize, "A row's menu offers Customize Sidebar", in: app) else { return }
        customize.tap()
        waitUntil("The editor opens", in: app) { app.buttons["sidebar-editor-done"].exists }
    }

    @MainActor
    private func closeEditor(in app: XCUIApplication) {
        let done = app.buttons["sidebar-editor-done"].firstMatch
        done.tap()
        waitUntil("The editor closes", in: app) { !done.exists }
    }

    @MainActor
    private func accounts(in app: XCUIApplication) -> Int {
        app.descendants(matching: .any).matching(identifier: "account-button").count
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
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
