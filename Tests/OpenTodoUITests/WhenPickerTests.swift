import XCTest

#if os(iOS)
/// The When sheet on iPhone (WP-37b), on the English fixture data: an overdue task is
/// rescheduled to tomorrow in three taps (swipe, Schedule, Tomorrow), leaves Overdue, and
/// Undo brings it back; Overdue › Reschedule moves the whole group.
final class WhenPickerTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testRescheduleOverdueTaskToTomorrowAndUndo() {
        let app = launch()
        let row = element("task-row-fixture-en-renew-passport", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Renew passport is overdue")

        // Tap 1: swipe the row; tap 2: Schedule.
        row.swipeLeft()
        let schedule = button("row-action-schedule", label: "Schedule", in: app)
        XCTAssertTrue(schedule.waitForPresence(timeout: 5), "The swipe offers Schedule")
        schedule.tap()

        let tomorrow = app.buttons["when-choice-tomorrow"].firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5), "The When sheet shows Tomorrow")
        XCTAssertTrue(tomorrow.isHittable, "Tomorrow is visible when the sheet opens")
        XCTAssertTrue(tomorrow.label.hasPrefix("Tomorrow, "), "VoiceOver names the date: \(tomorrow.label)")
        XCTAssertTrue(app.buttons["when-choice-this-evening"].exists)
        XCTAssertTrue(app.buttons["when-choice-someday"].exists)
        // The month calendar is on screen with the quick choices, without scrolling (issue #406).
        let calendar = element("when-calendar", in: app)
        XCTAssertTrue(calendar.exists, "The sheet has a calendar")
        XCTAssertTrue(calendar.isHittable, "The calendar is visible when the sheet opens")
        let noDate = app.buttons["when-choice-no-date"].firstMatch
        XCTAssertLessThan(noDate.frame.maxY, calendar.frame.minY + 1, "The calendar follows the quick choices")
        XCTAssertLessThan(
            calendar.frame.midY, app.windows.firstMatch.frame.maxY, "More than half of the calendar is on screen")

        // Tap 3: Tomorrow. The sheet closes and the task leaves Overdue.
        tomorrow.tap()
        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The change can be undone") {
            XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5), "Picking a choice closes the sheet")
            XCTAssertTrue(row.waitForNonExistence(timeout: 5), "The task leaves Today")
        }
        undo.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Undo brings the task back to Overdue")
    }

    @MainActor
    func testOverdueMoveAllToToday() {
        let app = launch()
        let header = element("today-overdue-header", in: app)
        XCTAssertTrue(header.waitForExistence(timeout: 10), "Today has an Overdue group")
        let passport = element("task-row-fixture-en-renew-passport", in: app)
        XCTAssertTrue(passport.exists)

        let reschedule = button("when-reschedule-overdue", label: "Reschedule", in: app)
        XCTAssertTrue(reschedule.waitForPresence(timeout: 5))
        reschedule.tap()
        let moveAll = button("when-move-all-to-today", label: "Move All to Today", in: app)
        XCTAssertTrue(moveAll.waitForPresence(timeout: 5))
        moveAll.tap()

        // One undo step for the whole group, named after the choice (issue #121). The
        // toast goes away after a few seconds, so check it before the slower list checks.
        XCTAssertTrue(app.staticTexts["Moved to Today"].waitForExistence(timeout: 5), "The toast names the choice")
        let undo = app.buttons["undo-button"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5))

        XCTAssertTrue(header.waitForNonExistence(timeout: 5), "No overdue task is left")
        // Undo before the toast's 6 seconds run out; the task list is checked after it.
        XCTAssertTrue(undo.isHittable, "The toast is still up")
        undo.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 5), "Undo brings the group back to Overdue")
        XCTAssertTrue(passport.exists, "The tasks stay in Today")
    }

    /// Quick Add's date chip offers every When choice (issue #121).
    @MainActor
    func testQuickAddDateChipOffersThisEveningAndSomeday() {
        let app = launch()
        tapAddTask(in: app)
        let date = element("quick-add-date", in: app)
        XCTAssertTrue(date.waitForPresence(timeout: 5))
        date.tap()

        let evening = app.buttons["when-choice-this-evening"].firstMatch
        XCTAssertTrue(evening.waitForExistence(timeout: 5), "The date chip offers This Evening")
        XCTAssertTrue(app.buttons["when-choice-someday"].exists, "and Someday")
        evening.tap()
        XCTAssertTrue(evening.waitForNonExistence(timeout: 5), "Picking a choice closes the sheet")
        XCTAssertTrue(date.label.contains("This Evening"), "The chip shows the choice: \(date.label)")
    }

    @MainActor
    func testRescheduleAllOpensTheWhenSheet() {
        let app = launch()
        let reschedule = button("when-reschedule-overdue", label: "Reschedule", in: app)
        XCTAssertTrue(reschedule.waitForPresence(timeout: 10))
        reschedule.tap()
        let rescheduleAll = button("when-reschedule-all", label: "Reschedule All…", in: app)
        XCTAssertTrue(rescheduleAll.waitForPresence(timeout: 5))
        rescheduleAll.tap()

        XCTAssertTrue(app.buttons["when-choice-tomorrow"].waitForExistence(timeout: 5))
        XCTAssertTrue(element("when-calendar", in: app).exists, "The sheet has a calendar")
        XCTAssertTrue(app.buttons["when-choice-no-date"].exists)
        app.buttons["when-cancel"].firstMatch.tap()
        XCTAssertTrue(app.buttons["when-choice-tomorrow"].waitForNonExistence(timeout: 5), "Cancel closes")
        XCTAssertTrue(element("today-overdue-header", in: app).exists, "Nothing changed")
    }

    // MARK: - Helpers

    /// English fixture data on Today.
    @MainActor
    private func launch() -> XCUIApplication {
        .launchWithFixtures()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A button by identifier, or by its label where the system drops the identifier
    /// (swipe actions, menu items).
    @MainActor
    private func button(_ identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let byID = app.buttons[identifier].firstMatch
        if byID.waitForExistence(timeout: 2) { return byID }
        return app.buttons[label].firstMatch
    }
}
#endif

#if os(macOS)
/// The When popover on the Mac (WP-37b): ⌘S ↓ ↩ reschedules the selected task to
/// tomorrow; ⌘Z undoes it. The macOS CI job runs this on the Mac's screen
/// (`scripts/ci/mac-ui-tests.sh`, docs/workflow.md, "macOS UI tests").
final class WhenPopoverTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCommandSDownReturnReschedulesToTomorrow() {
        // English fixture data in one fresh window (MacLaunchArguments, issue #160).
        let app = XCUIApplication.launchMac()

        app.pressKey("2", modifierFlags: .command)  // View › Today, focuses the list
        let bill = app.descendants(matching: .any).matching(identifier: "task-row-fixture-en-electricity-bill")
            .firstMatch
        XCTAssertTrue(bill.waitForExistence(timeout: 10), "The oldest overdue task comes first")
        app.pressKey(.downArrow, modifierFlags: [])

        app.pressKey("s", modifierFlags: .command)
        let tomorrow = app.buttons["when-choice-tomorrow"].firstMatch
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5), "⌘S opens the When popover")
        app.pressKey(.downArrow, modifierFlags: [])
        app.pressKey(.return, modifierFlags: [])

        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5), "Return applies and closes")
        XCTAssertTrue(bill.waitForNonExistence(timeout: 5), "The task leaves Today")
        app.pressKey("z", modifierFlags: .command)
        XCTAssertTrue(bill.waitForExistence(timeout: 5), "⌘Z brings it back")
    }
}
#endif
