import XCTest

#if os(iOS)
/// iPhone Search (WP-36) on the English fixture data: "Go to" and the on-device line
/// for a blank query; the search field shown as soon as the tab opens (#129); results
/// grouped as tasks, then projects; and the last row,
/// "Add '…' as Task", opening Quick Add with the query as the title.
final class SearchTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testGroupsAndAddAsTaskPrefillsQuickAdd() throws {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch()
        openSearchTab(in: app)

        // Blank query: projects to go to, and what Search sends (nothing).
        XCTAssertTrue(element("search-go-to", in: app).waitForExistence(timeout: 10), "A blank query offers Go to")
        XCTAssertTrue(element("search-project-fixture-en-project-home", in: app).exists)
        XCTAssertTrue(element("search-on-device", in: app).exists, "The on-device line is shown")

        // The field is there when the tab opens: no tapping the tab again, no pulling the
        // list down (issue #129).
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "The Search tab shows its search field")
        XCTAssertTrue(field.isHittable, "The search field is visible without pulling the list down")
        if !hasKeyboardFocus(field) { field.tap() }
        // Key delivery and rendering the groups are separate. On a busy runner
        // the first accessibility query after typing took over 20 seconds.
        app.typeText("garden")
        waitForValue("garden", of: field, timeout: 30, "The search field received the complete query")

        // A single accessibility query took 27 s on CI. Read each result state
        // once so labels and positions come from the same layout.
        var results: [String: any XCUIElementSnapshot] = [:]
        waitForScreen("The matching task, project and Add as Task row appear together", in: app, timeout: 30) { screen in
            results = screen
            return results["search-group-tasks"] != nil && results["search-group-projects"] != nil
                && results["task-row-fixture-en-paint-shed"] != nil
                && results["search-project-fixture-en-project-garden"] != nil
                && results["search-add-task"] != nil
        }
        let tasks = try XCTUnwrap(results["search-group-tasks"])
        let projects = try XCTUnwrap(results["search-group-projects"])
        let add = try XCTUnwrap(results["search-add-task"])
        XCTAssertEqual(tasks.label, "Tasks", "VoiceOver reads the group's name")
        XCTAssertEqual(projects.label, "Projects")
        XCTAssertLessThan(tasks.frame.minY, projects.frame.minY, "Tasks come before projects")
        XCTAssertEqual(add.elementType, .button)
        XCTAssertEqual(add.label, "Add “garden” as Task")
        XCTAssertLessThan(projects.frame.minY, add.frame.minY, "Add as task is the last row")
        app.buttons["search-add-task"].firstMatch.tap()

        let title = element("quick-add-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Quick Add opens")
        waitForValue("garden", of: title, "The title is the query")

        // Leave nothing behind: the prefilled draft counts as edited.
        app.buttons["quick-add-cancel"].tap()
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForPresence(timeout: 5))
        discard.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        draftCleanup.draftWasDiscarded()
    }

    /// Signing out forgets the last search: the window doesn't keep it, so whoever signs
    /// in next doesn't find it in the Search tab. The fixture data stays the same owner
    /// across the new sign-in, which would otherwise get the window's whole state back.
    @MainActor
    func testSignOutForgetsTheSearch() {
        // What the window stored has to be read again after the new sign-in.
        let app = XCUIApplication.launchWithFixtures(resetsNavigation: false)
        openSearchTab(in: app)
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "The Search tab shows its search field")
        if !hasKeyboardFocus(field) { field.tap() }
        // A search an earlier run left in this window.
        if let value = field.value as? String, !value.isEmpty, value != field.placeholderValue {
            app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
        }
        // The Search key closes the keyboard over the tab bar and keeps the search.
        app.typeText("garden\n")
        waitForValue("garden", of: field, timeout: 30, "The search field received the query")

        // Sign Out from Settings, confirmed.
        let today = app.tabBars.buttons["Today"]
        if today.waitForExistence(timeout: 5) { today.tap() } else { app.buttons["Today"].firstMatch.tap() }
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 10), "Today has the account button")
        account.tap()
        let accountPage = app.buttons["settings-page-account"].firstMatch
        XCTAssertTrue(accountPage.waitForPresence(timeout: 5))
        accountPage.tap()
        let signOut = app.buttons["settings-sign-out"].firstMatch
        XCTAssertTrue(signOut.waitForPresence(timeout: 5))
        signOut.tap()
        let confirm = app.buttons["signOut.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForPresence(timeout: 5), "Signing out asks first")
        confirm.tap()

        // Signed in again on fake auth (the Access login, as on the test server).
        app.enterServer()
        let login = app.buttons["signIn.cloudflareLogin"]
        XCTAssertTrue(login.waitForPresence(timeout: 10))
        login.tap()
        app.enterAPIToken()
        app.expectSignedIn(connection: "Connected through your Cloudflare Access login")
        app.buttons["signIn.start"].tap()

        openSearchTab(in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertTrue(
            element("search-go-to", in: app).waitForExistence(timeout: 10),
            "The search is blank again: it offers Go to")
        XCTAssertNotEqual(field.value as? String, "garden", "The last search is gone")
    }

    // MARK: - Helpers

    /// English fixture data on Today, with no search text or draft from an earlier run.
    @MainActor
    private func launch() -> XCUIApplication {
        .launchWithFixtures()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Selects the Search tab: its tab bar button, the search field the system may show
    /// in the tab bar in its place, or the Search button beside the bar (iPhone Duo
    /// folded) and the sidebar's Search row (regular width), which are buttons outside a
    /// tab bar.
    @MainActor
    private func openSearchTab(in app: XCUIApplication) {
        let tab = app.tabBars.buttons["Search"]
        if tab.waitForExistence(timeout: 10) {
            tab.tap()
        } else if app.searchFields.firstMatch.exists {
            app.searchFields.firstMatch.tap()
        } else {
            app.buttons["Search"].firstMatch.tap()
        }
    }

    @MainActor
    private func hasKeyboardFocus(_ element: XCUIElement) -> Bool {
        (element.value(forKey: "hasKeyboardFocus") as? Bool) ?? false
    }
}
#endif
