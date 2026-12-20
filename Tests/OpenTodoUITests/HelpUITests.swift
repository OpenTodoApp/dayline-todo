import XCTest

#if os(iOS)
/// Settings › Help on iPhone: the list, an article, its links and the search.
final class HelpUITests: XCTestCase {
    @MainActor
    func testReadAndSearchHelp() {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures()
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 12))
        account.tap()

        // Read the sheet and its first rows together while the form is appearing.
        waitForScreen("Settings opens with its Sync row", in: app) { screen in
            screen["settings-close"] != nil && screen["settings-page-sync"]?.elementType == .button
        }
        let help = app.buttons["settings-help"].firstMatch
        let sync = app.buttons["settings-page-sync"].firstMatch
        for _ in 0..<4 {
            if help.exists && help.isHittable { break }
            if sync.exists && sync.isHittable { sync.swipeUp() } else { app.swipeUp() }
        }
        waitUntil("Help can be tapped", in: app) { help.exists && help.isHittable }
        help.tap()

        let first = app.descendants(matching: .any)["help-row-first-steps"].firstMatch
        XCTAssertTrue(first.waitForPresence(timeout: 5), "Help lists its articles")
        first.tap()
        let title = app.staticTexts["help-article-title"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The article opens")
        XCTAssertEqual(title.label, "First steps with Dayline")
        XCTAssertTrue(app.buttons["settings-close"].firstMatch.exists, "Settings can be closed from an article")
        app.navigationBars.buttons.element(boundBy: 0).tap()

        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForPresence(timeout: 5))
        field.tap()
        field.typeText("recurring")
        waitForScreen("The search finds the article by a word it doesn't use", in: app) { screen in
            screen["help-row-repeating-tasks"] != nil && screen["help-row-first-steps"] == nil
        }
    }
}
#endif

#if os(macOS)
/// Help › Dayline Help (⌘?) on the Mac: its own window with a list, articles and Back.
final class MacHelpUITests: XCTestCase {
    @MainActor
    func testHelpMenuOpensTheGuide() {
        continueAfterFailure = false
        let app = XCUIApplication.launchMac()
        app.menuBars.menuBarItems["Help"].click()
        let command = app.menuItems["Dayline Help"].firstMatch
        XCTAssertTrue(command.waitForPresence(timeout: 5), "The Help menu has Dayline Help")
        command.click()

        let window = app.windows["help"].firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 5), "The help has its own window")
        moveClearOfSystemAlert(window, in: app)
        let first = window.scrollViews["help-article-first-steps"].firstMatch
        let server = window.scrollViews["help-article-connect-server"].firstMatch
        let back = window.buttons["help-back"].firstMatch
        waitUntil("First steps opens without history", in: app) { first.exists && back.exists && !back.isEnabled }

        window.descendants(matching: .any)["help-row-connect-server"].firstMatch.click()
        waitUntil("Connect your server opens", in: app) { server.exists && back.isEnabled }
        back.click()
        waitUntil("Back shows First steps again", in: app) { first.exists && !server.exists && !back.isEnabled }
    }
}
#endif
