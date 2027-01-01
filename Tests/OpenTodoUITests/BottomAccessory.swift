import XCTest

/// The iPhone's floating bottom bars in UI tests: the tab bar and its bottom accessory
/// (Add task, or the undo status "Completed: Buy milk · Undo"; `PhoneAccessory` in the app).
///
/// - Rows scroll under the floating bars. XCUITest calls a row under the accessory
///   hittable, but a tap there lands on the accessory and opens Quick Add, so a test that
///   taps a row's circle first scrolls the row clear of the bars
///   (``XCTestCase/scrollClearOfBottomBars(_:in:attempts:)``).
/// - Scrolling a list down minimises the tab bar (docs/design.md, "Tab bar on scroll"), and
///   the accessory then sits inline with it. Inline, the undo status shows only Undo and
///   Add task; the text of what Undo undoes is then Undo's accessibility value instead of a
///   text of its own. ``XCTestCase/checkUndoStatus(_:undo:in:file:line:)`` reads it in
///   either placement (issue #221: a test that scrolled found no "Marked as not done: …"
///   text, because the accessory was inline).
extension XCTestCase {
    /// Scrolls the list until `element` is on screen, below the navigation bar and clear of
    /// the floating Quick Add accessory and the tab bar. Does not scroll when it already is.
    ///
    /// A row that does not exist yet (lists build rows lazily) is brought up a screenful at
    /// a time. A row that exists is dragged only as far as it needs: a whole swipe once
    /// carried the sixth row of Today past the top, under the navigation bar and the pinned
    /// section header, where a tap at its circle reached the header instead (issue #221).
    /// Each check is recorded as an activity with the frames it compared, so a failure's
    /// activity log shows where the row was.
    @MainActor
    func scrollClearOfBottomBars(
        _ element: XCUIElement,
        in app: XCUIApplication,
        attempts: Int = 6,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        var moved = false
        for _ in 0..<attempts {
            let present = moved ? element.waitForExistence(timeout: 1) : element.waitForPresence(timeout: 1)
            guard present, isUsable(element.frame) else {
                app.swipeUp()
                moved = true
                continue
            }
            // A row read while the list still glides is somewhere else a moment later, and
            // a tap then only stops the scroll (seen on CI): wait until it stands still.
            if moved { waitUntilStill(element) }
            let frame = element.frame
            let top = topBarsBottom(in: app)
            let bottom = bottomBarsTop(in: app)
            let fits = frame.minY >= top && frame.maxY <= bottom
            let rows = "Row from y \(Int(frame.minY)) to \(Int(frame.maxY))"
            let free = "free from y \(Int(top)) to \(Int(bottom))"
            XCTContext.runActivity(named: "\(rows); \(free): \(fits ? "clear" : "moving it")") { _ in }
            if fits { return }
            let margin: CGFloat = 24
            drag(app, by: frame.maxY > bottom ? bottom - margin - frame.maxY : top + margin - frame.minY)
            moved = true
        }
        XCTAssertTrue(element.exists, "\(element) is on screen", file: file, line: line)
    }

    /// Checks that the accessory's undo status says `expected` ("Completed: Buy milk"): as
    /// its text while the tab bar is expanded, or as the accessibility value of `undo`
    /// while the accessory is inline with the minimised tab bar.
    @MainActor
    func checkUndoStatus(
        _ expected: String,
        undo: XCUIElement,
        in app: XCUIApplication,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        let text = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", expected)).firstMatch
        if text.exists { return }
        XCTAssertEqual(
            undo.value as? String, expected,
            "The accessory says what Undo undoes (inline: as Undo's value; expanded: no text \"\(expected)\")",
            file: file, line: line)
    }

    /// Waits until `element`'s frame is the same in two reads 0.2 seconds apart, at most
    /// `timeout` seconds.
    @MainActor
    private func waitUntilStill(_ element: XCUIElement, timeout: TimeInterval = 3) {
        let deadline = Date().addingTimeInterval(timeout)
        var last = element.frame
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            let frame = element.frame
            if frame == last { return }
            last = frame
        }
    }

    /// Where the floating Quick Add accessory or the tab bar starts, whichever is higher.
    /// A tab bar that stands on the trailing edge (iPhone Duo folded: 69 pt wide, as high
    /// as the window) is beside the rows, not below them, and does not count: with it the
    /// free space ended at y 0, and every row was dragged about without ever being clear.
    @MainActor
    private func bottomBarsTop(in app: XCUIApplication) -> CGFloat {
        let bars = [app.buttons["quick-add-open"].firstMatch, app.tabBars.firstMatch].filter(\.exists)
        return bars.map(\.frame).filter(isUsable).filter { $0.width > $0.height }.map(\.minY).min()
            ?? app.frame.maxY
    }

    /// Where the navigation bar ends (with a large title, below the title). With several
    /// bars in the hierarchy (one per tab's stack), the highest end, so a bar of another
    /// tab never holds a row back.
    @MainActor
    private func topBarsBottom(in app: XCUIApplication) -> CGFloat {
        app.navigationBars.allElementsBoundByIndex.map(\.frame).filter(isUsable).map(\.maxY).min() ?? 0
    }

    /// Drags the list content by `dy` points (negative: up), slowly and holding at the
    /// end, so it does not glide on. At most 40 % of the window per drag.
    @MainActor
    private func drag(_ app: XCUIApplication, by dy: CGFloat) {
        let limit = app.frame.height * 0.4
        let distance = max(-limit, min(limit, dy))
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: distance < 0 ? 0.6 : 0.3))
        let end = start.withOffset(CGVector(dx: 0, dy: distance))
        #if os(iOS)
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        #else
        start.press(forDuration: 0.05, thenDragTo: end)
        #endif
    }
}

/// A frame that can be compared: finite and not empty. XCUITest reports some elements with
/// an invalid frame ("Invalid frame dimension (negative or non-finite)").
private func isUsable(_ frame: CGRect) -> Bool {
    !frame.isNull && !frame.isInfinite && frame.minY.isFinite && frame.maxY.isFinite && frame.height > 0
}
