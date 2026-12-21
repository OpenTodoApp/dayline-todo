import XCTest

#if os(iOS)
final class LabsAccessUITests: XCTestCase {
    @MainActor
    func testVersionRevealsSwitchAndSampleServers() {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures(defaults: ["LabsAccess.revealed": "NO"])
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 12))
        account.tap()
        let about = app.buttons["settings-page-about"].firstMatch
        for _ in 0..<3 where !about.exists { app.buttons["settings-page-sync"].firstMatch.swipeUp() }
        XCTAssertTrue(about.waitForPresence(timeout: 5))
        about.tap()
        let version = app.descendants(matching: .any)["settings-app-version"].firstMatch
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        let toggleID = "labs-multi-server-toggle"
        let openID = "labs-multi-server-open"
        let toggle = app.descendants(matching: .any).matching(identifier: toggleID).firstMatch
        XCTAssertFalse(toggle.exists)
        version.tap(withNumberOfTaps: 5, numberOfTouches: 1)
        waitForScreen("Five taps reveal Labs with Multi-Server off", in: app) { screen in
            screen[toggleID]?.value as? String == "0" && screen[openID] == nil
        }
        // SwiftUI exposes the row and its nested switch separately.
        let control = toggle.switches.firstMatch
        waitUntil("The Labs switch is ready to tap", in: app) {
            control.exists && control.isEnabled && control.isHittable
        }
        control.tap()
        waitForScreen("Enabling Multi-Server offers the lab", in: app) { screen in
            screen[toggleID]?.value as? String == "1" && screen[openID]?.elementType == .button
        }
        let open = app.buttons[openID].firstMatch
        open.tap()
        let samples = app.buttons["Try two sample servers"].firstMatch
        XCTAssertTrue(samples.waitForPresence(timeout: 6))
        samples.tap()
        let today = app.buttons["labs-today"].firstMatch
        XCTAssertTrue(today.waitForPresence(timeout: 5))
        today.tap()
        XCTAssertTrue(app.staticTexts["Alpha · Launch"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Beta · Launch"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["labs-multi-server-done"].firstMatch.tap()
        let hide = app.buttons["labs-hide"].firstMatch
        XCTAssertTrue(hide.waitForPresence(timeout: 5))
        hide.tap()
        waitForScreen("Hiding Labs removes both controls from About", in: app) { screen in
            screen["settings-app-version"] != nil && screen[toggleID] == nil && screen[openID] == nil
        }
    }
}
#endif
