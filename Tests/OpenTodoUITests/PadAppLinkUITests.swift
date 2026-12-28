import XCTest

#if os(iOS)
/// Links to other apps (issue #120, docs/app-links.md) on iPad, as `SettingsTests` checks them
/// on iPhone: a note's link asks first and shows the whole address, query and fragment
/// included, and Cancel stores nothing, even with "Don't ask again" on. The task stands in the
/// inspector beside its list here, and Settings and the question are sheets over both.
final class PadAppLinkUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    @MainActor
    func testAppLinkShowsTheFullAddressAndCancelNeverRemembersTheChoice() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("SettingsTests covers the iPhone")
        }
        let app = XCUIApplication.launchWithFixtures(defaults: [
            "OpenTodoResetSettings": "YES", "OpenTodoStubPermissions": "YES",
        ])
        let row = element(SampleAppLink.task, in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 15), "Today shows its tasks after the launch")
        try requireWideSidebar(element("wide-sidebar-today", in: app))

        let asks = app.switches["settings-app-link-ask-\(SampleAppLink.scheme)"].firstMatch
        allowSampleApp(in: app)
        XCTAssertTrue(asks.waitForPresence(timeout: 5), "The app has its switch")
        XCTAssertEqual(asks.value as? String, "1", "A new app asks before opening")
        closeSettings(in: app)

        waitUntil("The task can be opened", in: app) { row.exists && row.isHittable }
        row.staticTexts.firstMatch.tap()
        let notes = element("task-notes-field", in: app)
        guard ready(notes, "The inspector shows the empty notes", in: app) else { return }
        // Both iPads lost the middle of a single typeText while the inspector resized.
        // Insert the link as one edit and verify it before testing the consent sheet.
        guard paste(SampleAppLink.note, into: notes, "Notes", in: app) else { return }
        element("task-title-field", in: app).tap()

        optOutThenCancel(in: app)
        // Checked before the link is pressed again: a stored choice would open it unasked.
        openPrivacy(scrollingTo: asks, in: app)
        XCTAssertEqual(asks.value as? String, "1", "Cancel did not store the choice")
        closeSettings(in: app)
        optOutThenCancel(in: app)
    }

    /// Opens the link in the notes, checks the question, turns "Don't ask again" on and
    /// cancels. The choice is off each time the question appears.
    @MainActor
    private func optOutThenCancel(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        pressLeadingLink(of: element("task-notes-formatted", in: app), in: app)
        let shown = element("app-link-address", in: app)
        waitForScreen("The whole address is shown and the choice starts off", in: app, file: file, line: line) {
            $0["app-link-address"]?.label == SampleAppLink.address
                && $0["app-link-stop-asking"]?.value as? String == "0"
        }
        let remember = element("app-link-stop-asking", in: app)
        // The row's middle is its label. Only the switch in it changes the choice.
        let control = remember.switches.firstMatch
        guard ready(control, "The switch can be tapped", in: app, file: file, line: line)
        else { return }
        // `tap()` lifts the finger after 67 ms. If the app's main thread stands still longer than
        // that on a busy Mac, it handles both ends of the touch at once and the switch ignores
        // it. This is still one touch, held long enough for its ends to arrive apart.
        control.press(forDuration: 1)
        waitForScreen("The choice is on before cancelling", in: app, file: file, line: line) { screen in
            screen["app-link-stop-asking"]?.value as? String == "1"
        }

        app.buttons["app-link-cancel"].firstMatch.tap()
        XCTAssertTrue(shown.waitForNonExistence(timeout: 5), "Cancel closes the question", file: file, line: line)
        // Handing over an address nobody takes ends in an alert.
        XCTAssertFalse(
            app.alerts.firstMatch.waitForExistence(timeout: 1), "Cancel opens nothing", file: file, line: line)
        XCTAssertEqual(app.state, .runningForeground, "Dayline stays in front", file: file, line: line)
    }

    /// Adds the made-up app in Settings › Privacy and leaves the page open.
    ///
    /// The Add button adds it, not Return: Return puts the keyboard away while the sheet
    /// stays, and UIKit animates the sheet for that even with animations off. QuartzCore
    /// (iOS 27.2) then reports the start of these animations from two threads within
    /// microseconds. Now and then both report the same one, UIKit counts an animation that
    /// never ends, and every later wait for the app to idle takes its full 60 s. After Add the
    /// keyboard stays and goes with the sheet, without these animations. `SettingsTests`
    /// covers Return in this field on iPhone.
    @MainActor
    private func allowSampleApp(in app: XCUIApplication) {
        let field = app.textFields["settings-app-links-field"].firstMatch
        openPrivacy(scrollingTo: field, in: app)
        guard paste(SampleAppLink.scheme, into: field, "The field for an app's scheme", in: app) else { return }
        let add = app.buttons["settings-app-links-add"].firstMatch
        guard ready(add, "The app can be added", in: app) else { return }
        add.tap()
        XCTAssertTrue(
            element("settings-app-link-\(SampleAppLink.scheme)", in: app).waitForPresence(timeout: 5),
            "The app is on the list")
    }

    /// Inserts `text` into the empty `field` as one edit, with Paste, and checks that it
    /// arrived whole.
    /// - Returns: Whether the field holds `text`.
    @MainActor
    private func paste(
        _ text: String, into field: XCUIElement, _ name: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        UIPasteboard.general.string = text
        field.tap()
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: field)
        XCTAssertEqual(
            XCTWaiter.wait(for: [focused], timeout: 5), .completed, "\(name) has the keyboard", file: file, line: line)
        let paste = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "label == 'Paste' AND (elementType == %d OR elementType == %d)",
                XCUIElement.ElementType.menuItem.rawValue, XCUIElement.ElementType.button.rawValue)
        ).firstMatch
        field.tap()
        if !paste.waitForExistence(timeout: 3) { field.press(forDuration: 1) }
        guard ready(paste, "\(name) offers Paste", in: app, file: file, line: line) else { return false }
        paste.tap()
        return waitForValue(text, of: field, "\(name) holds the whole text", file: file, line: line)
    }

    /// Opens Settings › Privacy and scrolls until `target` can be used: the sheet builds its
    /// rows only once they scroll into view.
    @MainActor
    private func openPrivacy(
        scrollingTo target: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let account = app.buttons["account-button"].firstMatch
        guard ready(account, "The account button can be tapped", in: app, file: file, line: line)
        else { return }
        account.tap()
        XCTAssertTrue(
            app.buttons["settings-close"].firstMatch.waitForExistence(timeout: 5), "Settings opens", file: file,
            line: line)
        let page = app.buttons["settings-page-privacy"].firstMatch
        _ = page.waitForPresence(timeout: 3)
        for _ in 0..<4 {
            if page.exists && page.isHittable { break }
            app.swipeUp()
        }
        guard ready(page, "Settings lists Privacy", in: app, file: file, line: line) else { return }
        page.tap()
        XCTAssertTrue(
            element("settings-privacy-location", in: app).waitForExistence(timeout: 5), "Privacy opens", file: file,
            line: line)
        for _ in 0..<6 {
            if target.exists && target.isHittable { break }
            app.swipeUp()
        }
        _ = ready(target, "The apps for links are on screen", in: app, file: file, line: line)
    }

    @MainActor
    private func closeSettings(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let close = app.buttons["settings-close"].firstMatch
        guard ready(close, "Settings can be closed", in: app, file: file, line: line) else { return }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5), "Settings closes", file: file, line: line)
    }

    /// Read the frame and enabled state together. Query hit testing only once the sheet
    /// has stopped moving, since each live attribute fetch traverses the iPad's full UI.
    @MainActor
    private func ready(
        _ control: XCUIElement, _ description: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        var previous: CGRect?
        return waitUntil(description, in: app, file: file, line: line) {
            guard let state = try? control.snapshot(), state.isEnabled, !state.frame.isEmpty else {
                previous = nil
                return false
            }
            defer { previous = state.frame }
            return state.frame == previous && control.isHittable
        }
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
