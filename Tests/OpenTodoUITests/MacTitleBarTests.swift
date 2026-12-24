#if os(macOS)
import XCTest

/// ``MacTitleBar`` with the frames of real windows. No app is launched and nothing is
/// clicked, so a change to the grips shows here before a window stays under an alert.
final class MacTitleBarTests: XCTestCase {
    /// The system's alert on the 1728 × 1117 screen of the CI Mac, and where a window goes
    /// below it.
    private let alert = CGRect(x: 647, y: 236, width: 434, height: 186)
    private let target: CGFloat = 442

    private let size = CGSize(width: 1100, height: 700)
    private let failed = CGPoint(x: 391, y: 105)

    /// Where the sidebar's button is. The same width of the sidebar has both, depending on how
    /// it got that width.
    private enum SidebarButton: CaseIterable {
        /// It ends 4 points before the sidebar's edge.
        case atTheEdge
        /// Right behind the window's buttons, as after a sidebar that had no more room.
        case atTheWindowButtons
    }

    /// The main window in Today with a sidebar of that width. The horizontal places are those
    /// XCUITest reported in private CI. They and the vertical ones are also what the same
    /// layout gives in a window that is never shown. The bell starts 4 points behind the
    /// sidebar's edge; the rest stays at the right.
    private func mainWindow(
        at origin: CGPoint, sidebar: CGFloat, button: SidebarButton = .atTheEdge, inspector: CGFloat? = nil,
        width: CGFloat = 1100
    ) -> MacTitleBar {
        let right = width - 1100
        var frames = [18, 41, 64].map { CGRect(x: $0, y: 18, width: 16, height: 16) }
        switch button {
        case .atTheEdge: frames.append(CGRect(x: max(92, sidebar - 44), y: 0, width: 40, height: 52))
        case .atTheWindowButtons: frames.append(CGRect(x: 92, y: 0, width: 44, height: 52))
        }
        frames += [
            CGRect(x: sidebar - 0.5, y: 0, width: 0.5, height: 700),
            CGRect(x: sidebar + 4, y: 0, width: 44, height: 52),
            CGRect(x: right + 580, y: 0, width: 54, height: 52),
            CGRect(x: right + 646, y: 12, width: 30, height: 28),
            CGRect(x: right + 678, y: 0, width: 40, height: 52),
            CGRect(x: right + 718, y: 0, width: 45, height: 52),
            CGRect(x: right + 766, y: 7, width: 327, height: 38),
            CGRect(x: right + 770, y: 8, width: 29, height: 36),
        ]
        if let inspector { frames.append(CGRect(x: width - inspector, y: 0, width: 0.5, height: 700)) }
        return MacTitleBar(
            window: CGRect(origin: origin, size: CGSize(width: width, height: size.height)),
            controls: frames.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    }

    /// Every grip is on the title bar and not at its corners, 5 points or more beside each
    /// control, and its entire path stays 5 points or more beside the alert.
    private func assertClear(
        _ grips: [CGFloat], of bar: MacTitleBar, to target: CGFloat, alert: CGRect? = nil, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for grip in grips {
            let press = CGPoint(x: bar.window.minX + grip, y: bar.window.minY + MacTitleBar.gripDepth)
            XCTAssertTrue(
                bar.window.insetBy(dx: 20, dy: 0).contains(press), "\(message): \(grip) is at a corner or outside",
                file: file, line: line)
            for control in bar.controls {
                let distance = max(control.minX - press.x, press.x - control.maxX)
                XCTAssertGreaterThanOrEqual(
                    distance, 5, "\(message): \(grip) is too close to \(control)", file: file, line: line)
            }
            let path = MacTitleBar.path(of: bar.window, at: grip, to: target)
            XCTAssertTrue(path.contains(press), "\(message): \(grip) starts off its path", file: file, line: line)
            XCTAssertFalse(
                path.insetBy(dx: -5, dy: 0).intersects(alert ?? self.alert),
                "\(message): \(grip) is too close to the alert", file: file, line: line)
        }
    }

    /// Private run 51554269222 dragged at 100, 160, 770 and 1082, and the window never moved.
    /// It didn't record the sidebar's width. At the narrowest all four are on controls, and
    /// the title between the bell and the alert is free, where that run never tried.
    func testFindsTheTitleBesideTheAlertWithTheNarrowestSidebar() throws {
        let bar = mainWindow(at: failed, sidebar: 140)
        for old in [100, 160, 770, 1082] as [CGFloat] {
            let column = failed.x + old
            XCTAssertTrue(bar.controls.contains { $0.minX <= column && column <= $0.maxX }, "\(old) is on a control")
        }
        let grips = bar.grips(to: target, clearOf: [alert])
        let first = try XCTUnwrap(grips.first, "There is a grip")
        XCTAssertTrue((188...256).contains(first), "\(first) is on the title, between the bell and the alert")
        assertClear(grips, of: bar, to: target, "Narrowest sidebar")
    }

    /// The other order of width and place: at 220 points the bell is under the alert, and the
    /// room is between the window's buttons and the sidebar's.
    func testFindsTheRoomAboveAWiderSidebar() throws {
        let bar = mainWindow(at: failed, sidebar: 220)
        let grips = bar.grips(to: target, clearOf: [alert])
        let first = try XCTUnwrap(grips.first, "There is a grip")
        XCTAssertTrue((80...176).contains(first), "\(first) is between the buttons")
        assertClear(grips, of: bar, to: target, "Sidebar of 220 points")
    }

    /// The window of six tests on efa2ee0f in private CI, with the 13 controls it reported (in
    /// whole points) and no grip. The alert covers 140 to 574 of its 1100 points, and with it
    /// the title.
    private let covered = CGPoint(x: 507, y: 221)

    private func coveredWindow(at origin: CGPoint) -> MacTitleBar {
        mainWindow(at: origin, sidebar: 144, button: .atTheWindowButtons, inspector: 270)
    }

    func testFindsTheGapsBesideAnAlertOverTheTitle() {
        let bar = coveredWindow(at: covered)
        let reported: [ClosedRange<CGFloat>] = [
            18...34, 41...57, 64...80, 92...136, 143.5...144, 148...192, 580...634, 646...676, 678...718, 718...763,
            766...1093, 770...799, 830...830.5,
        ]
        XCTAssertEqual(
            bar.controls.map { $0.minX - covered.x...$0.maxX - covered.x }.sorted { $0.lowerBound < $1.lowerBound },
            reported, "The window as reported")

        let down = bar.grips(to: target, clearOf: [alert])
        XCTAssertEqual(down.sorted(), [86, 640], "Behind the window's buttons, and behind New Task")
        assertClear(down, of: bar, to: target, "Down")

        let moved = coveredWindow(at: CGPoint(x: covered.x, y: target))
        let back = moved.grips(to: covered.y, clearOf: [alert])
        XCTAssertEqual(back.sorted(), [86, 640], "The same on the way back")
        assertClear(back, of: moved, to: covered.y, "Back")
    }

    /// Each of the two gaps on its own, and neither: then there is no grip, also not in the
    /// 7 points between the window's buttons, which such an alert leaves free.
    func testAnAlertOverTheGapsLeavesNoGrip() {
        let bar = coveredWindow(at: covered)
        func alert(over columns: ClosedRange<CGFloat>) -> CGRect {
            CGRect(
                x: covered.x + columns.lowerBound, y: 236, width: columns.upperBound - columns.lowerBound, height: 186)
        }
        let left = alert(over: 90...574)
        XCTAssertEqual(bar.grips(to: target, clearOf: [left]), [640])
        assertClear([640], of: bar, to: target, alert: left, "Alert over the left gap")
        let right = alert(over: 140...635)
        XCTAssertEqual(bar.grips(to: target, clearOf: [right]), [86])
        assertClear([86], of: bar, to: target, alert: right, "Alert over the right gap")
        XCTAssertEqual(bar.grips(to: target, clearOf: [alert(over: 90...635)]), [])
        XCTAssertEqual(bar.grips(to: target, clearOf: [left, right]), [], "Two alerts")
    }

    /// 10 points between two neighbors are enough, wherever they are and whether one of them is
    /// a divider. Less isn't: 9 points are between the buttons of Settings.
    func testHowNarrowAGapCanBe() {
        for start in [86, 86.25, 299.5, 640.75] as [CGFloat] {
            for neighbor in [40, 0.5] as [CGFloat] {
                func grips(_ gap: CGFloat) -> (MacTitleBar, [CGFloat]) {
                    let window = CGRect(origin: covered, size: size)
                    // The control in front of the gap or the divider, then all that follows it.
                    let frames = [
                        CGRect(x: 0, y: 0, width: start - 6, height: 52),
                        CGRect(x: start - neighbor, y: 0, width: neighbor, height: 700),
                        CGRect(x: start + gap, y: 0, width: size.width - start - gap, height: 52),
                    ]
                    let bar = MacTitleBar(
                        window: window, controls: frames.map { $0.offsetBy(dx: covered.x, dy: covered.y) })
                    return (bar, bar.grips(to: target, clearOf: []))
                }
                for gap in [10, 10.5, 11.25, 12, 14] as [CGFloat] {
                    let (bar, found) = grips(gap)
                    XCTAssertEqual(found, [start + gap / 2], "\(gap) points from \(start)")
                    assertClear(found, of: bar, to: target, alert: .null, "\(gap) points from \(start)")
                }
                for gap in [0, 3.5, 7, 7.5, 9, 9.75] as [CGFloat] {
                    XCTAssertEqual(grips(gap).1, [], "\(gap) points from \(start)")
                }
            }
        }
    }

    private func assertGripsBothWays(
        _ place: String, from y: CGFloat, file: StaticString = #filePath, line: UInt = #line,
        window: (CGFloat) -> MacTitleBar
    ) {
        for (from, to) in [(y, target), (target, y)] {
            let bar = window(from)
            let grips = bar.grips(to: to, clearOf: [alert])
            XCTAssertFalse(grips.isEmpty, "\(place), \(from) to \(to): no grip", file: file, line: line)
            assertClear(grips, of: bar, to: to, "\(place), \(from) to \(to)", file: file, line: line)
        }
    }

    /// Each width the sidebar can have, wherever a run before left the window, down and back up.
    func testEveryGripIsClearForAnySidebarAndPlace() {
        for sidebar in stride(from: 140, through: 340, by: 4) as StrideThrough<CGFloat> {
            for x in stride(from: 0, through: 628, by: 4) as StrideThrough<CGFloat> {
                for y in [33, 105, 327] as [CGFloat] {
                    assertGripsBothWays("Sidebar \(sidebar), window at \(x)", from: y) {
                        mainWindow(at: CGPoint(x: x, y: $0), sidebar: sidebar)
                    }
                }
            }
        }
    }

    /// The same in small steps around the window that had no grip: half points, a window a bit
    /// wider or narrower, both places of the sidebar's button, with and without the inspector.
    func testEveryGripIsClearNearTheCoveredTitle() {
        for button in SidebarButton.allCases {
            for sidebar in stride(from: 140, through: 147.5, by: 0.5) as StrideThrough<CGFloat> {
                for x in stride(from: 440, through: 565, by: 2.5) as StrideThrough<CGFloat> {
                    for (width, inspector) in [(1100, nil), (1100, 270), (1093.5, 270), (1108, 260.5)]
                        as [(CGFloat, CGFloat?)]
                    {
                        let place = "Sidebar \(sidebar), button \(button), \(width) wide, window at \(x)"
                        assertGripsBothWays(place, from: covered.y) {
                            mainWindow(
                                at: CGPoint(x: x, y: $0), sidebar: sidebar, button: button, inspector: inspector,
                                width: width)
                        }
                    }
                }
            }
        }
    }

    /// Settings has its tabs in a second row, under the title. They leave the title free.
    func testTabsBelowTheTitleDoNotCount() throws {
        let window = CGRect(x: 554, y: 404, width: 880, height: 528)
        let buttons = [9, 32, 55].map { CGRect(x: window.minX + $0, y: 413, width: 14, height: 14) }
        let tabs = CGRect(x: 562, y: 436, width: 864, height: 56)
        let bar = MacTitleBar(window: window, controls: buttons + [tabs])
        let grips = bar.grips(to: target, clearOf: [alert])
        let first = try XCTUnwrap(grips.first, "There is a grip")
        XCTAssertGreaterThan(window.minX + first, alert.maxX)
        assertClear(grips, of: MacTitleBar(window: window, controls: buttons), to: target, "Settings")
    }

    /// No room is no reason to press on a control or on the alert.
    func testNoRoomGivesNoGrip() {
        let bar = mainWindow(at: failed, sidebar: 220)
        let wide = CGRect(x: 380, y: 236, width: 1120, height: 186)
        XCTAssertEqual(bar.grips(to: target, clearOf: [wide]), [])
        let toolbar = CGRect(origin: failed, size: CGSize(width: 1100, height: 52))
        XCTAssertEqual(MacTitleBar(window: bar.window, controls: [toolbar]).grips(to: target, clearOf: [alert]), [])
    }

    /// An alert the window doesn't pass is not in the way.
    func testOnlyAnAlertOnTheWayCounts() {
        let bar = mainWindow(at: failed, sidebar: 220)
        let below = CGRect(x: 380, y: 600, width: 1120, height: 186)
        XCTAssertEqual(bar.grips(to: target, clearOf: [below]), bar.grips(to: target, clearOf: []))
        XCTAssertFalse(bar.grips(to: target, clearOf: [below]).isEmpty)
    }
}
#endif
