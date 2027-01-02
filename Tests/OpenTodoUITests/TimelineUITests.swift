import XCTest

#if os(iOS)
/// Today's timeline on iPhone (issue #68, docs/timeline.md) without a drag: a block's menu and
/// the editor move a task and set its duration, the change shows in the list and after a tab
/// change, and Undo takes it back.
///
/// Every test uses "Write stand-up notes", which the English fixtures put at 08:00 today
/// whatever the time is. Its steps are counted from its own time, so what the tests expect
/// doesn't depend on the clock. Only the hour the timeline scrolls to at first does, so the
/// block is brought on screen before it is used (``bringOnScreen(_:in:)``). Free time starts at
/// the current time and is not used.
final class TimelineUITests: XCTestCase {
    /// The block's title, time, duration and project are one label for VoiceOver.
    private static let block = "timeline-block-fixture-en-stand-up-notes"
    private static let options = "timeline-options-fixture-en-stand-up-notes"
    private static let row = "task-row-fixture-en-stand-up-notes"

    override func setUp() {
        continueAfterFailure = false
    }

    /// Move Later in the block's menu: a quarter hour later and lower on the day, the same time
    /// after another tab and in the list, and back with Undo.
    @MainActor
    func testMoveLaterStaysAcrossTabsAndTheListAndCanBeUndone() {
        let app = launch(asTimeline: false)
        // The list is the default. Its menu is complete once the tasks are there.
        let anyRow = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'task-row-fixture-'")).firstMatch
        waitUntil("Today starts as a list", in: app) { anyRow.exists }
        showToday(as: "Timeline", in: app)
        let block = element(Self.block, in: app)
        bringOnScreen(block, in: app)
        waitForTimes(["8:00"], of: block, "The task is at its due time", in: app)

        let before = chooseFromBlockMenu("Move Later", in: app)
        waitForTimes(["8:15"], of: block, "The task moves a quarter hour", in: app)
        waitUntil("The block moves down from y \(before.minY), now \(block.frame)", in: app) {
            block.frame.minY > before.minY + 4
        }
        waitForUndoStatus("Time changed", in: app)

        select(tab: "Inbox", in: app)
        waitUntil("The Inbox shows", in: app) { element("task-row-fixture-en-buy-milk", in: app).exists }
        select(tab: "Today", in: app)
        waitForTimeline(in: app)
        bringOnScreen(block, in: app)
        waitForTimes(["8:15"], of: block, "Today is still a timeline, with the new time", in: app)

        // The list reads the stored task, not the timeline's state.
        showToday(as: "List", in: app)
        let row = element(Self.row, in: app)
        scrollClearOfBottomBars(row, in: app)
        waitForTimes(["8:15"], of: row, "The list shows the new time", in: app)
        showToday(as: "Timeline", in: app)
        let moved = bringOnScreen(block, in: app)
        waitForTimes(["8:15"], of: block, "The timeline shows the new time again", in: app)

        undo(in: app)
        waitForTimes(["8:00"], of: block, "Undo restores the time", in: app)
        waitUntil("The block moves back up from y \(moved.minY), now \(block.frame)", in: app) {
            block.frame.minY < moved.minY - 4
        }
    }

    /// Make Longer in the block's menu, then a duration chosen in the editor: the block gets an
    /// end and grows, the duration is still there after another tab, and each change is one Undo.
    @MainActor
    func testDurationFromTheMenuAndTheEditorCanBeUndone() {
        let app = launch(asTimeline: true)
        waitForTimeline(in: app)
        let block = element(Self.block, in: app)
        bringOnScreen(block, in: app)
        waitForTimes(["8:00"], of: block, "The task has a start only", in: app)
        XCTAssertTrue(block.label.contains("No duration"), "The block says so: \(block.label)")

        // A step counts from the 30 minutes a task without a duration is drawn with.
        let unset = chooseFromBlockMenu("Make Longer", in: app)
        waitForTimes(["8:00", "8:45"], of: block, "The task takes 45 minutes", in: app)
        waitUntil("The block grows from \(unset.height) pt, now \(block.frame)", in: app) {
            block.frame.height > unset.height * 1.2
        }
        waitForUndoStatus("Duration changed", in: app)
        undo(in: app)
        waitForTimes(["8:00"], of: block, "Undo removes the duration", in: app)
        XCTAssertTrue(block.label.contains("No duration"), "The block says so again: \(block.label)")

        chooseFromBlockMenu("Edit Time and Duration…", in: app)
        let save = app.buttons["timeline-editor-save"].firstMatch
        waitUntil("The editor opens", in: app) { save.exists }
        XCTAssertFalse(save.isEnabled, "There is nothing to save yet")
        chooseNinetyMinutes(in: app)
        guard waitForStableControl(save, "The new duration can be saved", in: app) else { return }
        save.tap()
        XCTAssertTrue(save.waitForNonExistence(timeout: UIWait.timeout), "Save closes the editor")

        waitForTimes(["8:00", "9:30"], of: block, "The task takes 90 minutes and starts as before", in: app)
        waitUntil("The block is as long as its duration, was \(unset.height) pt, now \(block.frame)", in: app) {
            block.frame.height > unset.height * 2
        }
        waitForUndoStatus("Duration changed", in: app)

        select(tab: "Inbox", in: app)
        waitUntil("The Inbox shows", in: app) { element("task-row-fixture-en-buy-milk", in: app).exists }
        select(tab: "Today", in: app)
        waitForTimeline(in: app)
        bringOnScreen(block, in: app)
        waitForTimes(["8:00", "9:30"], of: block, "The duration is still there", in: app)

        undo(in: app)
        waitForTimes(["8:00"], of: block, "Undo removes the duration in one step", in: app)
        XCTAssertTrue(block.label.contains("No duration"), "The block says so again: \(block.label)")
    }

    /// At the largest text size the tasks without a time scroll along above taller hours. The
    /// block's menu is still in reach and moves and resizes the task.
    @MainActor
    func testMenuMovesAndResizesAtLargestTextSize() {
        let app = launch(asTimeline: true, textSize: "UICTContentSizeCategoryAccessibilityXXXL")
        waitForTimeline(in: app)
        let block = element(Self.block, in: app)
        bringOnScreen(block, in: app)
        waitForTimes(["8:00"], of: block, "The task is at its due time", in: app)
        let window = app.windows.firstMatch.frame
        let options = app.buttons[Self.options].firstMatch
        XCTAssertTrue(window.contains(block.frame), "The block fits \(window): \(block.frame)")
        XCTAssertTrue(window.contains(options.frame), "Its menu fits \(window): \(options.frame)")
        XCTAssertGreaterThan(block.frame.width, window.width * 0.4, "Leave room for the title beside the hour and menu")
        XCTAssertTrue(block.label.contains("Write stand-up notes"), "VoiceOver reads the whole title")

        let before = chooseFromBlockMenu("Move Later", in: app)
        waitForTimes(["8:15"], of: block, "The task moves a quarter hour", in: app)
        waitUntil("The block moves down from y \(before.minY), now \(block.frame)", in: app) {
            block.frame.minY > before.minY + 4
        }
        waitForUndoStatus("Time changed", in: app)
        undo(in: app)
        waitForTimes(["8:00"], of: block, "Undo restores the time", in: app)

        let unset = chooseFromBlockMenu("Make Longer", in: app)
        waitForTimes(["8:00", "8:45"], of: block, "The task takes 45 minutes", in: app)
        waitUntil("The block grows from \(unset.height) pt, now \(block.frame)", in: app) {
            block.frame.height > unset.height * 1.2
        }
        waitForUndoStatus("Duration changed", in: app)
        undo(in: app)
        waitForTimes(["8:00"], of: block, "Undo removes the duration", in: app)
    }

    // MARK: - Steps

    /// English fixture data on Today, at a fixed text size and without calendar events, whatever
    /// the simulator or an earlier test left behind.
    /// - Parameter asTimeline: Starts with the timeline; `false` starts as the app does.
    @MainActor
    private func launch(asTimeline: Bool, textSize: String = "UICTContentSizeCategoryL") -> XCUIApplication {
        var defaults = [
            (key: "UIPreferredContentSizeCategoryName", value: textSize),
            // Not the data the app stores, so it reads the default: events are off.
            (key: "OpenTodoCalendarEventsPreferences", value: "off"),
        ]
        if asTimeline { defaults.append((key: "OpenTodoTodayLayout", value: "timeline")) }
        return .launchWithFixtures(defaultPairs: defaults, flags: [], resetsNavigation: true)
    }

    /// Chooses List or Timeline in Today's "…" menu.
    @MainActor
    private func showToday(as layout: String, in app: XCUIApplication) {
        let more = app.buttons["list-more-menu"].firstMatch
        guard waitForStableControl(more, "Today's … menu can be opened", in: app) else { return }
        more.tap()
        tapMenuItem(layout, in: app)
        let timeline = element("day-timeline", in: app)
        waitUntil("Today shows as \(layout)", in: app) { timeline.exists == (layout == "Timeline") }
    }

    /// Opens the block's menu and chooses `item`.
    /// - Returns: Where the block was before.
    @MainActor
    @discardableResult
    private func chooseFromBlockMenu(_ item: String, in app: XCUIApplication) -> CGRect {
        let frame = bringOnScreen(element(Self.block, in: app), in: app)
        let options = app.buttons[Self.options].firstMatch
        guard waitForStableControl(options, "The block's menu can be opened", in: app) else { return frame }
        options.tap()
        tapMenuItem(item, in: app)
        return frame
    }

    /// The timeline's menu items have no identifiers, so they are found by their English text.
    @MainActor
    private func tapMenuItem(_ label: String, in app: XCUIApplication) {
        let item = app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
        guard waitForStableControl(item, "The menu offers \(label)", in: app) else { return }
        item.tap()
    }

    /// Chooses "1 hr, 30 min" as the duration in the open editor.
    @MainActor
    private func chooseNinetyMinutes(in app: XCUIApplication) {
        let duration = element("timeline-editor-duration", in: app)
        // It is below the free times, and how many there are depends on the time of day.
        for _ in 0..<4 where !(duration.exists && duration.isHittable) { app.swipeUp(velocity: .slow) }
        guard waitForStableControl(duration, "The editor has a duration", in: app) else { return }
        // Near the trailing edge, where the value opens the menu.
        duration.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
        // The whole label, so the row of a free time that is as long doesn't match. `\s` also
        // takes the no-break spaces the system may format it with.
        let ninety = NSPredicate(format: "label MATCHES %@", #"1\s*hr,?\s*30\s*min"#)
        let choice = app.buttons.matching(ninety).firstMatch
        guard waitForStableControl(choice, "The durations offer 90 minutes", in: app) else { return }
        choice.tap()
    }

    @MainActor
    private func select(tab name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        // A tab bar minimised by scrolling down shows only its own tab until the list goes back.
        for _ in 0..<3 where !(tab.exists && tab.isHittable) { drag(app, by: 120, in: freeArea(of: app)) }
        guard waitForStableControl(tab, "The \(name) tab can be tapped", in: app) else { return }
        tab.tap()
    }

    /// Taps Undo, once. It goes with the change it takes back and Redo takes its place, both in one
    /// read of the screen. The log names what shows and the block's times whenever they change. That
    /// tells a tap without effect, a tap on Add Task beside Undo (only Quick Add shows then) and an
    /// outdated screen apart.
    @MainActor
    private func undo(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let undo = app.buttons["undo-button"].firstMatch
        guard waitForStableControl(undo, "The change can be undone", in: app, file: file, line: line) else { return }
        undo.tap()
        let deadline = ProcessInfo.processInfo.systemUptime + UIWait.timeout
        var lastState = ""
        waitForScreen("One tap on Undo replaces it with Redo", in: app, file: file, line: line) { screen in
            let shown = ["undo-button", "redo-button", "quick-add-title"].filter { screen[$0] != nil }
            let times = screen[Self.block].map { Self.times(in: $0.label) } ?? []
            let state = "After Undo: \(shown), block at \(times)"
            if state != lastState {
                XCTContext.runActivity(named: state) { _ in }
                lastState = state
            }
            // A read that ends after the deadline comes too late, whatever it shows.
            return shown == ["redo-button"] && ProcessInfo.processInfo.systemUptime <= deadline
        }
    }

    // MARK: - Checks

    /// Waits until Today shows as the timeline, after a launch or a tab change.
    @MainActor
    private func waitForTimeline(in app: XCUIApplication) {
        waitUntil("Today shows as a timeline", in: app) { element("day-timeline", in: app).exists }
    }

    /// Waits until `element`'s label names exactly these times, for a block its start and, with
    /// a duration, its end.
    @MainActor
    private func waitForTimes(
        _ times: [String], of element: XCUIElement, _ what: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        var label = "no element"
        waitUntil("\(what): expected \(times), last label \"\(label)\"", in: app, file: file, line: line) {
            label = element.exists ? element.label : "no element"
            return Self.times(in: label) == times
        }
    }

    /// The clock times in `label` as "8:15", from "8:15 AM" as from "08:15": the simulator may
    /// use 24 hours, and the system's spaces and dashes between times change.
    private static func times(in label: String) -> [String] {
        label.matches(of: #/(\d{1,2}):(\d{2})/#).map { match in
            "\(Int(match.output.1) ?? 0):\(match.output.2)"
        }
    }

    /// Waits until the accessory says what Undo takes back: as a text, or as Undo's value while
    /// the tab bar is minimised.
    @MainActor
    private func waitForUndoStatus(
        _ expected: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let undo = app.buttons["undo-button"].firstMatch
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", expected)).firstMatch
        waitUntil("Undo is offered for \"\(expected)\"", in: app, file: file, line: line) {
            undo.exists && (text.exists || undo.value as? String == expected)
        }
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    // MARK: - Scrolling

    /// Scrolls the hours until `block` stands still between the bars. The timeline first shows
    /// the hour before now, which can be most of a day away from the block.
    ///
    /// Not ``scrollClearOfBottomBars(_:in:attempts:)``: it knows nothing of the tasks without a
    /// time, which stay above the hours, and starts its drags there.
    /// - Returns: The block's frame.
    @MainActor
    @discardableResult
    private func bringOnScreen(
        _ block: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> CGRect {
        var last = CGRect.null
        for _ in 0..<30 {
            let area = freeArea(of: app)
            let frame = block.exists ? block.frame : .null
            if frame.isNull || frame.isEmpty {
                // Off screen without a frame: 08:00 is above, unless it is still early.
                let isEarly = Calendar.current.component(.hour, from: Date()) < 8
                drag(app, by: isEarly ? -area.height : area.height, in: area)
            } else if frame.minY < area.minY + 8 {
                // Further than needed: a drag of a few points would not scroll.
                drag(app, by: area.minY + 40 - frame.minY, in: area)
            } else if frame.maxY > area.maxY - 8 {
                drag(app, by: area.maxY - 40 - frame.maxY, in: area)
            } else if frame == last {
                return frame
            } else {
                last = frame
                RunLoop.current.run(until: Date().addingTimeInterval(UIWait.interval))
                continue
            }
            last = .null
        }
        attachScreen(of: app)
        XCTFail("The block is not between the bars: \(block), free \(freeArea(of: app))", file: file, line: line)
        return .null
    }

    /// The part of the window where the hours are not covered: below the navigation bar and the
    /// tasks without a time, above the undo status, the accessory and the tab bar.
    @MainActor
    private func freeArea(of app: XCUIApplication) -> CGRect {
        func usableFrame(_ element: XCUIElement) -> CGRect? {
            guard element.exists else { return nil }
            let frame = element.frame
            return frame.isNull || frame.isInfinite || frame.isEmpty ? nil : frame
        }
        let window = app.windows.firstMatch.frame
        var top = usableFrame(app.navigationBars.firstMatch)?.maxY ?? window.minY
        // At the accessibility sizes they are higher than the window and scroll with the hours.
        if let untimed = usableFrame(element("timeline-untimed", in: app)), untimed.height < window.height / 2 {
            top = max(top, untimed.maxY)
        }
        let bars = [
            element("accessory-status-above", in: app), element("accessory-undo-status", in: app),
            app.buttons["quick-add-open"].firstMatch, app.tabBars.firstMatch,
        ]
        let bottom = bars.compactMap { usableFrame($0)?.minY }.filter { $0 > window.midY }.min() ?? window.maxY
        return CGRect(x: window.minX, y: top, width: window.width, height: max(bottom - top, 0))
    }

    /// Drags the content by `distance` points (negative: up), at most the height of `area`, and
    /// holds at the end so that it does not glide on. On the hours' labels at the leading edge,
    /// where there is no block to lift and no handle to pull.
    @MainActor
    private func drag(_ app: XCUIApplication, by distance: CGFloat, in area: CGRect) {
        let limit = max(area.height - 40, 0)
        let travel = min(max(distance, -limit), limit)
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: 40, dy: travel > 0 ? area.minY + 20 : area.maxY - 20))
        let end = start.withOffset(CGVector(dx: 0, dy: travel))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .default, thenHoldForDuration: 0.2)
    }
}
#endif
