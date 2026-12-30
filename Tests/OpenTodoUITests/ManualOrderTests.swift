import XCTest

#if os(iOS)
/// Sorting by hand on iPhone (issue #390) on the English fixture data: Move Up and Move
/// Down in a row's context menu in the Inbox and in Today (in the day order, and in the
/// due order, where the first move switches to the day order) and within a day of
/// Upcoming, a drag in the Inbox that reorders and triggers no swipe action, and a
/// section heading's menu on a long press (issue #389).
final class ManualOrderTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testInboxContextMenuMovesUpAndUndoRestores() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        let ideas = element("task-row-fixture-en-weekend-ideas", in: app)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        XCTAssertTrue(ideas.waitForExistence(timeout: 5))
        XCTAssertLessThan(milk.frame.minY, ideas.frame.minY, "Buy milk is first in the Inbox")

        ideas.press(forDuration: 1.2)
        let moveUp = button("row-action-move-up", label: "Move Up", in: app)
        XCTAssertTrue(moveUp.waitForPresence(timeout: 5), "The context menu offers Move Up")
        moveUp.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The move can be undone") {
            XCTAssertTrue(wait { ideas.frame.minY < milk.frame.minY }, "The task moved one place up")
        }
        undo.tap()
        XCTAssertTrue(wait { milk.frame.minY < ideas.frame.minY }, "Undo restores the order")
    }

    @MainActor
    func testFirstInboxRowOffersOnlyMoveDown() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(milk.waitForExistence(timeout: 10))
        milk.press(forDuration: 1.2)
        XCTAssertTrue(button("row-action-move-down", label: "Move Down", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(labelled("Move Up", in: app).exists, "The first row cannot move up")
    }

    @MainActor
    func testTodayContextMenuMovesDownAndUndoRestores() {
        // The account's Today is in the day order, as after Manual order in the web app.
        let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoFixtureScenario": "dayOrder"])
        tab("Today", in: app).tap()
        // The day's first two tasks in the due order: all-day, then 08:00.
        let plumber = element("task-row-fixture-en-call-plumber", in: app)
        let standUp = element("task-row-fixture-en-stand-up-notes", in: app)
        XCTAssertTrue(plumber.waitForExistence(timeout: 10))
        XCTAssertTrue(standUp.waitForExistence(timeout: 5))
        XCTAssertLessThan(plumber.frame.minY, standUp.frame.minY)

        plumber.press(forDuration: 1.2)
        let moveDown = button("row-action-move-down", label: "Move Down", in: app)
        XCTAssertTrue(moveDown.waitForExistence(timeout: 5), "Today's context menu offers Move Down")
        XCTAssertFalse(labelled("Move Up", in: app).exists, "The day's first task cannot move up")
        moveDown.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The move can be undone") {
            XCTAssertTrue(wait { standUp.frame.minY < plumber.frame.minY }, "The task moved one place down")
        }
        undo.tap()
        XCTAssertTrue(wait { plumber.frame.minY < standUp.frame.minY }, "Undo restores Today's due order")
    }

    /// Today in the due order (the default) offers the moves too; the first move switches
    /// the account to the day order, and Undo restores the due order.
    @MainActor
    func testTodayInDueOrderOffersMovesAndAMoveSwitchesToTheDayOrder() {
        let app = launch()
        tab("Today", in: app).tap()
        let plumber = element("task-row-fixture-en-call-plumber", in: app)
        let standUp = element("task-row-fixture-en-stand-up-notes", in: app)
        XCTAssertTrue(plumber.waitForExistence(timeout: 10))
        XCTAssertTrue(standUp.waitForExistence(timeout: 5))
        XCTAssertLessThan(plumber.frame.minY, standUp.frame.minY, "The due order: all-day, then 08:00")

        standUp.press(forDuration: 1.2)
        let moveUp = button("row-action-move-up", label: "Move Up", in: app)
        XCTAssertTrue(moveUp.waitForPresence(timeout: 5), "Today in the due order offers Move Up")
        moveUp.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The move can be undone") {
            XCTAssertTrue(wait { standUp.frame.minY < plumber.frame.minY }, "The task moved above the all-day task")
        }
        // Today is in the day order now: the moved task stays first and can only go down.
        standUp.press(forDuration: 1.2)
        XCTAssertTrue(button("row-action-move-down", label: "Move Down", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(labelled("Move Up", in: app).exists, "The day's first task cannot move up")
    }

    /// Upcoming shares Today's day order: a task moves within its day, here the two
    /// all-day tasks of the day after tomorrow, and Undo restores the due order.
    @MainActor
    func testUpcomingContextMenuMovesUpWithinTheDayAndUndoRestores() {
        let app = launch()
        tab("Upcoming", in: app).tap()
        let table = element("task-row-fixture-en-book-table", in: app)
        let membership = element("task-row-fixture-en-cancel-membership", in: app)
        scrollTo(membership, in: app)
        XCTAssertTrue(table.waitForExistence(timeout: 5))
        XCTAssertLessThan(table.frame.minY, membership.frame.minY, "The due order of the day")

        membership.press(forDuration: 1.2)
        let moveUp = button("row-action-move-up", label: "Move Up", in: app)
        XCTAssertTrue(moveUp.waitForExistence(timeout: 5), "Upcoming's context menu offers Move Up")
        XCTAssertFalse(labelled("Move Down", in: app).exists, "The day's last task cannot move down")
        moveUp.tap()

        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The move can be undone") {
            XCTAssertTrue(wait { membership.frame.minY < table.frame.minY }, "The task moved one place up in its day")
        }
        undo.tap()
        XCTAssertTrue(wait { table.frame.minY < membership.frame.minY }, "Undo restores Upcoming's due order")
    }

    @MainActor
    func testOverdueRowHasNoMoveActions() {
        let app = XCUIApplication.launchWithFixtures(defaults: ["OpenTodoFixtureScenario": "dayOrder"])
        tab("Today", in: app).tap()
        let overdue = element("task-row-fixture-en-renew-passport", in: app)
        XCTAssertTrue(overdue.waitForExistence(timeout: 10))
        overdue.press(forDuration: 1.2)
        XCTAssertTrue(button("row-action-priority", label: "Priority", in: app).waitForExistence(timeout: 5))
        XCTAssertFalse(labelled("Move Up", in: app).exists, "Overdue keeps its order")
        XCTAssertFalse(labelled("Move Down", in: app).exists, "Overdue keeps its order")
    }

    @MainActor
    func testDragReordersInboxWithoutSwipeAction() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let milk = "task-row-fixture-en-buy-milk"
        let ideas = "task-row-fixture-en-weekend-ideas"
        let photos = "task-row-fixture-en-print-photos"
        let initial = [milk, ideas, photos]
        let moved = [ideas, photos, milk]
        waitUntil("Both ends of the drag are hittable", in: app) {
            self.element(milk, in: app).isHittable && self.element(photos, in: app).isHittable
        }

        // Read all three rows together. A lifted row can briefly float above
        // another one, so require two settled, non-overlapping layouts.
        func settled(
            _ order: [String], _ description: String, requiresUndo: Bool = false, retryIfUnchanged: [CGRect]? = nil
        ) -> [CGRect] {
            var unchangedSince: TimeInterval?
            var mayRetry = retryIfUnchanged != nil
            var previous: [CGRect] = []
            var lastState = ""
            waitForScreen(description, in: app) { screen in
                let frames = order.compactMap { screen[$0]?.frame }
                let undo = screen["undo-button"] != nil
                let actions = screen.keys.filter { $0.hasPrefix("row-action-") }.sorted()
                let positions = initial.map { screen[$0]?.frame.minY.description ?? "missing" }
                let state = "Inbox y (milk, ideas, photos) \(positions), undo \(undo), actions \(actions)"
                if state != lastState {
                    XCTContext.runActivity(named: state) { _ in }
                    lastState = state
                }
                // Only repeat a missed lift. Never drag again after a move, menu or Undo.
                if mayRetry, let original = retryIfUnchanged {
                    let untouched = initial.compactMap { screen[$0]?.frame } == original && !undo && actions.isEmpty
                    let now = ProcessInfo.processInfo.systemUptime
                    if untouched {
                        if unchangedSince == nil { unchangedSince = now }
                        if let since = unchangedSince, now - since >= 2 {
                            previous = []
                            return true
                        }
                    } else {
                        mayRetry = false
                    }
                }
                guard frames.count == order.count, frames.allSatisfy({ !$0.isEmpty }),
                    zip(frames, frames.dropFirst()).allSatisfy({ $0.maxY <= $1.minY })
                else {
                    previous = []
                    return false
                }
                defer { previous = frames }
                return previous == frames && (!requiresUndo || undo)
            }
            return previous
        }

        let frames = settled(initial, "The Inbox starts with milk, ideas and photos")
        guard let first = frames.first, let last = frames.last else { return }
        // Cross a complete intervening row and drop below the last midpoint.
        // Keep both coordinates fixed to the app while the list moves.
        let frame = app.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let x = first.midX - frame.minX
        let start = origin.withOffset(CGVector(dx: x, dy: first.midY - frame.minY))
        let end = origin.withOffset(CGVector(dx: x, dy: last.maxY - last.height * 0.2 - frame.minY))
        // Start moving before the context menu takes the long press. On a
        // loaded simulator a later start can lift the row but leave it in place.
        start.press(forDuration: 0.4, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1.0)

        let screen = XCTAttachment(screenshot: app.screenshot())
        screen.name = "Inbox after the drag"
        screen.lifetime = .keepAlways
        add(screen)

        let result = settled(
            moved, "The drag moves milk or leaves the Inbox untouched", requiresUndo: true, retryIfUnchanged: frames)
        if result.isEmpty {
            start.press(forDuration: 0.6, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 1.0)
            _ = settled(moved, "Milk moves below photos and Undo appears", requiresUndo: true)
        }
        let undo = app.buttons["undo-button"].firstMatch
        XCTAssertFalse(app.buttons["row-action-complete"].exists, "The drag opened no swipe action")
        XCTAssertFalse(app.buttons["row-action-schedule"].exists, "The drag opened no swipe action")
        undo.tap()
        _ = settled(initial, "Undo restores all three Inbox positions")
    }

    @MainActor
    func testProjectMoveUpdatesFirstRowActionsAndUndoRestoresOrder() {
        let app = launch()
        tab("Projects", in: app).tap()
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()

        let report = element("task-row-fixture-en-expense-report", in: app)
        let slides = element("task-row-fixture-en-prepare-slides", in: app)
        XCTAssertTrue(report.waitForExistence(timeout: 5))
        XCTAssertTrue(slides.waitForPresence(timeout: 5))
        XCTAssertLessThan(report.frame.minY, slides.frame.minY)

        slides.press(forDuration: 1.2)
        let up = button("row-action-move-up", label: "Move Up", in: app)
        XCTAssertTrue(up.waitForPresence(timeout: 5))
        up.tap()
        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The project move can be undone") {
            XCTAssertTrue(wait { slides.frame.minY < report.frame.minY })
        }
        undo.tap()
        XCTAssertTrue(wait { report.frame.minY < slides.frame.minY })

        report.press(forDuration: 1.2)
        XCTAssertTrue(button("row-action-move-down", label: "Move Down", in: app).waitForPresence(timeout: 5))
        XCTAssertFalse(up.exists, "The restored first row can only move down")
    }

    @MainActor
    func testSectionHeadingOpensItsMenuOnLongPress() {
        let app = launch()
        tab("Projects", in: app).tap()
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()

        let meetings = element("section-heading-fixture-en-section-meetings", in: app)
        scrollTo(meetings, in: app)
        // A sliver above the tab bar can be hittable while the press lands behind it.
        let add = element("quick-add-open", in: app)
        if add.exists, meetings.frame.maxY > add.frame.minY {
            app.swipeUp(velocity: .slow)
        }
        XCTAssertEqual(meetings.label, "Meetings, 3 open tasks", "The heading is still one header for VoiceOver")
        meetings.press(forDuration: 1.2)
        let rename = labelled("Rename", in: app)
        XCTAssertTrue(rename.waitForExistence(timeout: 5), "A long press on the heading opens its menu")
        XCTAssertTrue(labelled("Move Up", in: app).exists)
        XCTAssertTrue(labelled("Move Down", in: app).exists)
        XCTAssertTrue(labelled("Delete…", in: app).exists)
        rename.tap()
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 5), "Rename asks for the new name")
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

    /// A tab bar item; falls back to any button with the name.
    @MainActor
    private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 5) { return tab }
        return app.buttons[name].firstMatch
    }

    /// A button by identifier, or by its label where the system drops the identifier
    /// (menu items).
    @MainActor
    private func button(_ identifier: String, label: String, in app: XCUIApplication) -> XCUIElement {
        let byID = app.buttons[identifier].firstMatch
        if byID.waitForExistence(timeout: 2) { return byID }
        let byLabel = app.buttons[label].firstMatch
        if byLabel.waitForExistence(timeout: 2) { return byLabel }
        return labelled(label, in: app)
    }

    /// Any element with exactly `label` (menu items are not always buttons).
    @MainActor
    private func labelled(_ label: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Waits until `condition` holds, up to `timeout`.
    @MainActor
    private func wait(timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }

    /// Scrolls the list up until `element` is on screen (lists build rows lazily).
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6) {
        for _ in 0..<attempts {
            if element.waitForExistence(timeout: 1), element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists, "\(element) is on screen")
    }
}
#endif
