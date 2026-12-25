import XCTest

#if os(iOS)
/// Upcoming on iPhone (WP-28, #62), on the English fixture data (dated around now):
/// tomorrow and the six days after it in the week strip and the list, a tap on a day
/// in the strip scrolling the list there, and Add task under a day capturing on that
/// day.
final class UpcomingTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testWeekStripShowsTheWeekAndScrollsToADay() {
        let app = launch()
        let days = stripDays(in: app)
        XCTAssertEqual(days.count, 7, "The strip shows tomorrow and six more days")

        let tomorrow = element("upcoming-day-\(days[0])", in: app)
        XCTAssertTrue(tomorrow.waitForExistence(timeout: 5))
        XCTAssertTrue(tomorrow.label.hasPrefix("Tomorrow"), "The first day is Tomorrow (\(tomorrow.label))")
        XCTAssertTrue(app.buttons["week-strip-\(days[0])"].isSelected, "Tomorrow is marked at first")

        // The last day of the week: its heading comes to the top of the list.
        let last = days[6]
        let stripButton = app.buttons["week-strip-\(last)"]
        stripButton.tap()
        let heading = element("upcoming-day-\(last)", in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 5), "The list scrolled to the tapped day")
        XCTAssertTrue(wait(until: heading.isHittable && heading.frame.minY < app.frame.midY))
        XCTAssertTrue(wait(until: stripButton.isSelected), "The tapped day is marked")
        XCTAssertFalse(app.buttons["week-strip-\(days[0])"].isSelected)
        let count = stripButton.value as? String ?? ""
        XCTAssertTrue(
            count.hasSuffix(" tasks") || count.hasSuffix(" task"),
            "VoiceOver reads the day's task count (\(count))")
    }

    @MainActor
    func testAddTaskFromADayAppearsUnderThatDay() {
        let app = launch()
        let days = stripDays(in: app)
        XCTAssertEqual(days.count, 7)
        let day = days[6]
        app.buttons["week-strip-\(day)"].tap()

        let add = element("upcoming-add-\(day)", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Each day has Add task")
        XCTAssertTrue(wait(until: add.isHittable))
        add.tap()

        let title = element("quick-add-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let focused = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "hasKeyboardFocus == true"), object: title)
        // The first keyboard on a freshly booted simulator can take several seconds.
        XCTAssertEqual(XCTWaiter.wait(for: [focused], timeout: 10), .completed, "The title is focused on open")
        app.typeText("Water the balcony plants\n")
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "Return saves and closes")

        let row = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", "Water the balcony plants")
        ).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), "The new task is in Upcoming")

        // Under that day: below its heading, above the next day's heading (if that
        // one is on screen).
        let heading = element("upcoming-day-\(day)", in: app)
        XCTAssertTrue(heading.waitForExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(row.frame.minY, heading.frame.maxY - 1, "The task is under its day")
        // Identifiers spell the day as yyyy-MM-dd, so later days sort after it.
        let laterHeadings = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH 'upcoming-day-'"))
            .allElementsBoundByIndex
            .filter { $0.identifier > "upcoming-day-\(day)" && $0.frame.minY > heading.frame.maxY }
        if let next = laterHeadings.min(by: { $0.frame.minY < $1.frame.minY }) {
            XCTAssertLessThan(row.frame.minY, next.frame.minY, "The task is not under a later day")
        }
    }

    /// Issue #188: a task planned by a time sector and no date (the fixture's "Clear out
    /// the garage", this week's sector) is listed under Time sectors after the days, with
    /// its sector read by VoiceOver; Do Today dates it, so it leaves Upcoming, and Undo
    /// brings it back.
    @MainActor
    func testPlannedTaskDoTodayAndUndo() {
        let app = launch()
        let rowID = "task-row-fixture-en-clear-garage"
        let row = element(rowID, in: app)
        // A row underneath the floating bars can be hittable while the bar receives the swipe.
        scrollClearOfBottomBars(row, in: app, attempts: 12)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "The planned task is in Upcoming")
        XCTAssertTrue(row.isHittable)
        XCTAssertTrue(row.label.contains("Time sector"), "VoiceOver reads the sector (\(row.label))")
        XCTAssertTrue(element("upcoming-planned", in: app).exists, "Under the Time sectors part")

        row.swipeLeft()
        let doToday = app.buttons.matching(identifier: "row-action-do-today").firstMatch
        XCTAssertTrue(doToday.waitForPresence(timeout: 5), "The swipe offers Do Today")
        doToday.tap()

        // The list removes this row and creates a new one on Undo. Resolving the
        // old element can stall XCTest for a minute even with a five-second wait.
        waitForScreen("Do Today removes the task from Upcoming and offers Undo", in: app) { screen in
            screen["upcoming-week-strip"] != nil && screen["undo-button"] != nil && screen[rowID] == nil
        }
        app.buttons["undo-button"].firstMatch.tap()
        waitForScreen("Undo puts the task back with its sector", in: app) { screen in
            screen["upcoming-planned"] != nil && screen[rowID]?.label.contains("Time sector") == true
        }
    }

    /// Issue #132: the title and the week strip stay where they are while the list refreshes,
    /// also when it is scrolled up and down again before the refresh is over. The strip marks
    /// the right day meanwhile and takes taps afterwards.
    @MainActor
    func testBarStaysInPlaceWhileRefreshing() {
        let app = launch(flags: ["--fixture-refresh-seconds=20"])
        let days = stripDays(in: app)
        let first = "upcoming-day-\(days[0])"
        let resting = element("upcoming-week-strip", in: app).frame

        pullDown(in: app)
        waitForScreen("The list makes room for the refresh", in: app) { screen in
            (screen[first]?.frame.minY ?? 0) > resting.maxY + 30
        }
        assertBar(isAt: resting, in: app, "While it refreshes")
        attach(app, "Refreshing")

        app.swipeUp(velocity: .fast)
        assertBar(isAt: resting, in: app, "Scrolled up while it refreshes")
        waitForMarkedDay(in: app, "Scrolled up while it refreshes")
        attach(app, "Scrolled up while refreshing")
        app.swipeDown(velocity: .fast)
        app.swipeDown(velocity: .fast)
        waitForScreen("It still refreshes", in: app) { screen in
            (screen[first]?.frame.minY ?? 0) > resting.maxY + 30
        }
        assertBar(isAt: resting, in: app, "Scrolled back while it refreshes")
        attach(app, "Scrolled back while refreshing")

        waitForScreen("The first day is back below the strip", in: app, timeout: 40) { screen in
            guard let heading = screen[first] else { return false }
            return abs(heading.frame.minY - resting.maxY) < 30
        }
        assertBar(isAt: resting, in: app, "After the refresh")
        attach(app, "After the refresh")

        let day = app.buttons["week-strip-\(days[3])"]
        day.tap()
        XCTAssertTrue(wait(until: day.isSelected), "The strip still takes taps")
    }

    /// Issue #132: scrolled by hand, the strip marks the day whose heading is below it, not
    /// one that has gone under the bar.
    @MainActor
    func testScrollingMarksTheDayBelowTheStrip() {
        let app = launch()
        for step in 1...4 {
            let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
            let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
            from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.3)
            waitForMarkedDay(in: app, "Scrolled \(step)")
            attach(app, "Scrolled \(step)")
        }
    }

    // MARK: - Helpers

    /// A slow pull on the list, as for a refresh.
    @MainActor
    private func pullDown(in app: XCUIApplication) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        from.press(forDuration: 0.05, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0.1)
    }

    /// The strip marks the first day whose heading is below it.
    @MainActor
    private func waitForMarkedDay(in app: XCUIApplication, _ when: String) {
        let edge = element("upcoming-week-strip", in: app).frame.maxY
        waitForScreen("\(when): the day below the strip is marked", in: app) { screen in
            let headings = screen.filter { $0.key.hasPrefix("upcoming-day-") && $0.value.frame.maxY > edge + 1 }
            guard let day = headings.keys.min()?.dropFirst("upcoming-day-".count) else { return false }
            return screen["week-strip-\(day)"]?.isSelected ?? true
        }
    }

    /// The week strip is at `frame`, and the title is above it.
    @MainActor
    private func assertBar(
        isAt frame: CGRect, in app: XCUIApplication, _ when: String, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let strip = element("upcoming-week-strip", in: app).frame
        XCTAssertEqual(strip.minY, frame.minY, accuracy: 1, "\(when): the strip stays", file: file, line: line)
        XCTAssertEqual(strip.height, frame.height, accuracy: 1, "\(when): the strip stays", file: file, line: line)
        let titles = app.staticTexts.matching(NSPredicate(format: "label == 'Upcoming'")).allElementsBoundByIndex
        for title in titles where title.frame.maxY > 0 && title.frame.minY < frame.maxY {
            XCTAssertLessThanOrEqual(
                title.frame.maxY, strip.minY + 1, "\(when): the title is above the strip", file: file, line: line)
        }
    }

    @MainActor
    private func attach(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor
    private func launch(flags: [String] = []) -> XCUIApplication {
        // English fixture data on Today with empty paths and no draft an earlier run left behind.
        let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoResetQuickAddDraft": "YES"], flags: flags)
        let tab = app.tabBars.buttons["Upcoming"]
        if tab.waitForExistence(timeout: 10) {
            tab.tap()
        } else {
            app.buttons["Upcoming"].firstMatch.tap()
        }
        XCTAssertTrue(element("upcoming-week-strip", in: app).waitForExistence(timeout: 10))
        return app
    }

    /// The strip's days in order, as their identifiers spell them ("2026-03-12").
    @MainActor
    private func stripDays(in app: XCUIApplication) -> [String] {
        let buttons = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'week-strip-'"))
        _ = wait(until: buttons.count == 7)
        return buttons.allElementsBoundByIndex
            .map { $0.identifier.replacingOccurrences(of: "week-strip-", with: "") }
            .sorted()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(until condition: @autoclosure () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }
}
#endif
