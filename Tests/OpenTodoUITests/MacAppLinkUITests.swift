#if os(macOS)
import XCTest

/// Links to other apps (issue #120, docs/app-links.md) on the Mac, as `SettingsTests` checks
/// them on iPhone: a note's link asks first and shows the whole address, query and fragment
/// included, and Cancel stores nothing, even with "Don't ask again" on. The app is allowed in
/// the Settings window, and the question is a sheet of the main window.
final class MacAppLinkUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testAppLinkShowsTheFullAddressAndCancelNeverRemembersTheChoice() {
        let app = XCUIApplication.launchMac(defaults: ["OpenTodoResetSettings": "YES"])
        let row = element(SampleAppLink.task, in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10), "Today shows its tasks after the launch")

        openPrivacy(in: app)
        let field = element("settings-app-links-field", in: app)
        XCTAssertTrue(field.waitForPresence(timeout: 5), "Privacy has the apps for links")
        field.click()
        field.typeText(SampleAppLink.scheme)
        app.pressKey(.return, modifierFlags: [])
        XCTAssertTrue(
            element("settings-app-link-\(SampleAppLink.scheme)", in: app).waitForPresence(timeout: 5),
            "The app is on the list")
        assertAsksBeforeOpening("A new app asks before opening", in: app)
        closeSettings(in: app)

        // The row may be clear while the inspector or the confirmation sheet is covered.
        moveClearOfSystemAlert(app.windows.firstMatch, in: app)
        row.click()
        let title = element("task-title-field", in: app)
        waitForValue(
            "Call the plumber about the dripping kitchen tap", of: title, "The inspector shows the selected task")
        let notes = element("task-notes-field", in: app)
        XCTAssertTrue(notes.waitForPresence(timeout: 5), "The inspector shows the empty notes")
        notes.click()
        notes.typeText(SampleAppLink.note)
        waitForValue(SampleAppLink.note, of: notes, "The note is typed as it stands")
        title.click()

        optOutThenCancel(in: app)
        // Checked before the link is clicked again: a stored choice would open it unasked.
        openPrivacy(in: app)
        assertAsksBeforeOpening("Cancel did not store the choice", in: app)
        closeSettings(in: app)
        // A click in a window that is not in front can do no more than bring it there. Let
        // the title take that one, not the link.
        title.click()
        optOutThenCancel(in: app)
    }

    /// Opens the link in the notes, checks the question, turns "Don't ask again" on and
    /// cancels. The choice is off each time the question appears.
    @MainActor
    private func optOutThenCancel(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        pressLeadingLink(of: element("task-notes-formatted", in: app), in: app)
        let shown = element("app-link-address", in: app)
        XCTAssertTrue(shown.waitForExistence(timeout: 10), "The link asks first", file: file, line: line)
        // AppKit has a selectable text's string as its value, SwiftUI a text's as its label.
        let texts = [shown.label, shown.title, shown.value as? String ?? ""]
        XCTAssertTrue(
            texts.contains(SampleAppLink.address), "The whole address is shown, not \(texts)", file: file, line: line)

        let remember = element("app-link-stop-asking", in: app)
        XCTAssertTrue(remember.waitForPresence(timeout: 5), file: file, line: line)
        XCTAssertEqual(switchValue(of: remember), 0, "The choice starts off", file: file, line: line)
        remember.click()
        waitUntil("The choice is on before cancelling", in: app, file: file, line: line) {
            remember.exists && switchValue(of: remember) == 1
        }

        app.windows.buttons["app-link-cancel"].firstMatch.click()
        XCTAssertTrue(shown.waitForNonExistence(timeout: 5), "Cancel closes the question", file: file, line: line)
        // Handing over an address nobody takes ends in an alert. That is a sheet as well, so
        // the question's own has to be gone first.
        let sheet = app.windows.sheets.firstMatch
        XCTAssertTrue(sheet.waitForNonExistence(timeout: 5), "No sheet is left", file: file, line: line)
        XCTAssertFalse(sheet.waitForExistence(timeout: 1), "Cancel opens nothing", file: file, line: line)
    }

    @MainActor
    private func assertAsksBeforeOpening(
        _ message: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let asks = element("settings-app-link-ask-\(SampleAppLink.scheme)", in: app)
        XCTAssertTrue(asks.waitForPresence(timeout: 5), "The app has its switch", file: file, line: line)
        XCTAssertEqual(switchValue(of: asks), 1, message, file: file, line: line)
    }

    @MainActor
    private func openPrivacy(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        app.pressKey(",", modifierFlags: .command)
        let privacy = app.toolbars.buttons["Privacy"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "⌘, opens Settings", file: file, line: line)
        moveClearOfSystemAlert(settingsWindow(in: app), in: app, file: file, line: line)
        privacy.click()
    }

    @MainActor
    private func closeSettings(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let privacy = app.toolbars.buttons["Privacy"].firstMatch
        settingsWindow(in: app).buttons[XCUIIdentifierCloseWindow].firstMatch.click()
        XCTAssertTrue(privacy.waitForNonExistence(timeout: 5), "Settings closes", file: file, line: line)
    }

    @MainActor
    private func settingsWindow(in app: XCUIApplication) -> XCUIElement {
        app.windows.containing(.button, identifier: "Account & Server").firstMatch
    }

    /// 1 for a switch that is on, 0 for one that is off. AppKit reports a number or a text.
    @MainActor
    private func switchValue(of control: XCUIElement) -> Int? {
        let value = control.value
        return (value as? NSNumber)?.intValue ?? (value as? String).flatMap { Int($0) }
    }

    /// Looks in the windows and their sheets only, not in the menu bar's Recent Items.
    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.windows.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
