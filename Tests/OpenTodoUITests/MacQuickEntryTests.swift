#if os(macOS)
import AppKit
import XCTest

/// The Mac Quick Entry panel (WP-43) on the English fixture data: File › Quick Entry
/// opens a floating panel with the title focused; Return saves to the Inbox and
/// closes it; Esc closes it without saving. Signed out, it asks to sign in first.
///
/// The global key itself is bound by the user in the Shortcuts app, which UI tests
/// can't drive; it opens the same panel through `OpenQuickAddIntent`.
///
/// The panel is an `NSPanel`, which XCUITest reports as a dialog, not a window; the
/// tests find it by its identifier on any element type. The macOS CI job runs them
/// (`scripts/ci/mac-ui-tests.sh`, docs/workflow.md, "macOS UI tests").
final class MacQuickEntryTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testReturnSavesToInboxAndCloses() {
        let app = launch()
        let title = openQuickEntry(in: app)
        let panel = quickEntryPanel(in: app)
        XCTAssertTrue(panel.exists, "The panel is an element the UI test can find")
        XCTAssertEqual(panel.title, "Quick Entry", "The panel has a title")
        assertCapturableWindow(panel)

        app.typeText("Pick up the dry cleaning")
        XCTAssertTrue(wait(for: title, value: "Pick up the dry cleaning"))
        app.pressKey(.return, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Return saves and closes the panel")

        app.pressKey("1", modifierFlags: .command)  // View › Inbox
        XCTAssertTrue(
            taskRows(titled: "Pick up the dry cleaning", in: app).firstMatch.waitForExistence(timeout: 5),
            "The task is in the Inbox")

        // A second capture starts empty.
        _ = openQuickEntry(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "An empty title can't be saved")
        app.pressKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testEscapeClosesWithoutSaving() {
        let app = launch()
        let panel = quickEntryPanel(in: app)

        // Nothing typed: Esc closes at once.
        _ = openQuickEntry(in: app)
        app.pressKey(.escape, modifierFlags: [])
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Esc closes the panel")

        // Typed text: Esc asks before the text is thrown away, like Quick Add.
        let title = openQuickEntry(in: app)
        app.typeText("Renew the library card")
        XCTAssertTrue(wait(for: title, value: "Renew the library card"))
        app.pressKey(.escape, modifierFlags: [])
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForPresence(timeout: 5), "An edited draft asks before it is discarded")
        discard.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Discard closes the panel")

        app.pressKey("1", modifierFlags: .command)  // View › Inbox
        XCTAssertTrue(element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 5))
        XCTAssertEqual(taskRows(titled: "Renew the library card", in: app).count, 0, "Nothing was saved")
    }

    /// Issue #191: letters typed one by one stay in order (the insertion point jumped to
    /// the start after the first letter: `R`, `ep` → `epR`), and the chips are Mac-sized
    /// controls, not 44 pt touch targets.
    @MainActor
    func testTypingKeepsOrderAndChipsAreMacSized() {
        let app = launch()
        let title = openQuickEntry(in: app)
        let panel = quickEntryPanel(in: app)

        var typed = ""
        for letter in ["R", "e", "p", "o"] {
            app.typeText(letter)
            typed += letter
            XCTAssertTrue(
                wait(for: title, value: typed), "The title reads \(typed) (\(String(describing: title.value)))")
            // The pauses span Quick Add's focus retries (6 × 300 ms).
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }

        for identifier in ["quick-add-date", "quick-add-priority", "quick-add-target"] {
            let control = panel.descendants(matching: .any).matching(identifier: identifier).firstMatch
            XCTAssertTrue(control.waitForExistence(timeout: 5), "\(identifier) exists")
            XCTAssertLessThanOrEqual(control.frame.height, 34, "\(identifier) is Mac-sized (\(control.frame))")
        }

        app.pressKey(.escape, modifierFlags: [])
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForPresence(timeout: 5))
        discard.click()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSignedOutAsksToSignInFirst() {
        // The sign-in flow on fake auth: `--show-sign-in` wins over `--fixtures`.
        let app = XCUIApplication.launchMac(flags: ["--show-sign-in"], waitsForWindow: false)

        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Quick Entry"]
        XCTAssertTrue(item.waitForPresence(timeout: 5))
        item.click()

        // Quick Entry waits a moment for a repository before it gives up.
        let message = element("quick-entry-sign-in", in: app)
        XCTAssertTrue(message.waitForExistence(timeout: 10), "Signed out, the panel asks to sign in first")
        XCTAssertTrue(text("Sign in to Dayline first", in: app).exists, "The message says why")
        XCTAssertTrue(app.buttons["quick-entry-open-app"].firstMatch.exists, "It offers Open Dayline")
        XCTAssertFalse(element("quick-add-title", in: app).exists, "No form that can't save")

        app.pressKey(.escape, modifierFlags: [])
        XCTAssertTrue(message.waitForNonExistence(timeout: 5), "Esc closes the panel")
    }

    // MARK: - Helpers

    /// English fixture data in one fresh window, no draft an earlier run left behind.
    @MainActor
    private func launch() -> XCUIApplication {
        let app = XCUIApplication.launchMac(waitsForWindow: false)
        XCTAssertTrue(element("task-row-fixture-en-call-plumber", in: app).waitForExistence(timeout: 10))
        return app
    }

    /// Chooses File › Quick Entry and returns the title field, checking that it has
    /// the keyboard focus.
    @MainActor
    private func openQuickEntry(in app: XCUIApplication) -> XCUIElement {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Quick Entry"]
        XCTAssertTrue(item.waitForPresence(timeout: 5))
        item.click()

        let panel = quickEntryPanel(in: app)
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "File › Quick Entry opens the panel")
        moveClearOfSystemAlert(panel, in: app)
        let title = panel.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: title)
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 5), .completed, "The title is focused on open")
        return title
    }

    /// The panel. XCUITest reports an `NSPanel` as a dialog, so this matches any type.
    @MainActor
    private func quickEntryPanel(in app: XCUIApplication) -> XCUIElement {
        element("quick-entry", in: app)
    }

    /// A text shown in the app. On the Mac, SwiftUI's `Text` exposes its string as the
    /// value of a static text rather than its label, so both (and the title) count.
    @MainActor
    private func text(_ string: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "label == %@ OR value == %@ OR title == %@", string, string, string)
        ).firstMatch
    }

    /// Finding F5 (docs/ux-concept.md §8): the panel is in the system's window list
    /// with Dayline as owner, a window number and the floating level, which is what
    /// `screencapture -l <window number>` needs. macOS only gives other apps' window
    /// names to a process with Screen Recording permission: with it the window is found
    /// by its name "Quick Entry", without it by the panel's frame (docs/workflow.md).
    @MainActor
    private func assertCapturableWindow(
        _ panel: XCUIElement, file: StaticString = #filePath, line: UInt = #line
    ) {
        let pids = Set(
            NSWorkspace.shared.runningApplications
                .filter { $0.localizedName == "Dayline" }
                .map { Int($0.processIdentifier) })
        XCTAssertFalse(pids.isEmpty, "Dayline is running", file: file, line: line)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let owned = list.filter { info in
            (info[kCGWindowOwnerPID as String] as? Int).map { pids.contains($0) } ?? false
        }
        let canReadNames = CGPreflightScreenCaptureAccess()
        let frame = panel.frame
        let match = owned.first { info in
            if canReadNames {
                return info[kCGWindowName as String] as? String == "Quick Entry"
            }
            guard let bounds = info[kCGWindowBounds as String] as? [String: Any],
                let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return abs(rect.minX - frame.minX) < 2 && abs(rect.minY - frame.minY) < 2
                && abs(rect.width - frame.width) < 2 && abs(rect.height - frame.height) < 2
        }
        XCTContext.runActivity(
            named: canReadNames
                ? "Window list: found by name" : "Window list: no Screen Recording permission, found by frame"
        ) { _ in }
        guard let match else {
            XCTFail("The panel is in the window list, owned by Dayline", file: file, line: line)
            return
        }
        XCTAssertEqual(match[kCGWindowOwnerName as String] as? String, "Dayline", file: file, line: line)
        let number = match[kCGWindowNumber as String] as? Int ?? 0
        XCTAssertGreaterThan(number, 0, "It has a window number for screencapture -l", file: file, line: line)
        XCTAssertEqual(
            match[kCGWindowLayer as String] as? Int, Int(CGWindowLevelForKey(.floatingWindow)),
            "It floats", file: file, line: line)
    }

    @MainActor
    private func taskRows(titled title: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", title))
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(for element: XCUIElement, value: String, timeout: TimeInterval = 5) -> Bool {
        let predicate = NSPredicate(format: "value == %@", value)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
#endif
