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

    /// The main window with a sidebar of that width. Taken from XCUITest's element tree of a
    /// window with a sidebar of 220 points, with the Timeline and Plan Today buttons that
    /// came later. The sidebar's button ends 4 points before its edge, the bell starts 4
    /// points behind it; the rest stays at the right.
    private func mainWindow(at origin: CGPoint, sidebar: CGFloat) -> MacTitleBar {
        let window = CGRect(origin: origin, size: size)
        let frames =
            [18, 41, 64].map { CGRect(x: $0, y: 18, width: 16, height: 16) } + [
                CGRect(x: sidebar - 44, y: 0, width: 40, height: 52),
                CGRect(x: sidebar - 0.5, y: 0, width: 0.5, height: 700),
                CGRect(x: sidebar + 4, y: 0, width: 44, height: 52),
                CGRect(x: 580, y: 0, width: 54, height: 52),
                CGRect(x: 642, y: 0, width: 121, height: 52),
                CGRect(x: 766, y: 7, width: 327, height: 38),
            ]
        return MacTitleBar(window: window, controls: frames.map { $0.offsetBy(dx: origin.x, dy: origin.y) })
    }

    private func assertClear(
        _ grips: [CGFloat], of bar: MacTitleBar, to target: CGFloat, _ message: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        for grip in grips {
            let press = CGPoint(x: bar.window.minX + grip, y: bar.window.minY + MacTitleBar.gripDepth)
            XCTAssertTrue(bar.window.contains(press), "\(message): \(grip) is outside", file: file, line: line)
            for control in bar.controls {
                let column = control.minX - 3...control.maxX + 3
                XCTAssertFalse(column.contains(press.x), "\(message): \(grip) is on \(control)", file: file, line: line)
            }
            let path = MacTitleBar.path(of: bar.window, at: grip, to: target)
            XCTAssertTrue(path.contains(press), "\(message): \(grip) starts off its path", file: file, line: line)
            XCTAssertFalse(path.intersects(alert), "\(message): \(grip) crosses the alert", file: file, line: line)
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

    /// Each width the sidebar can have, wherever a run before left the window, down and back up.
    func testEveryGripIsClearForAnySidebarAndPlace() {
        for sidebar in stride(from: 140, through: 340, by: 4) as StrideThrough<CGFloat> {
            for x in stride(from: 0, through: 628, by: 4) as StrideThrough<CGFloat> {
                for y in [33, 105, 327] as [CGFloat] {
                    let place = "Sidebar \(sidebar), window at \(x), \(y)"
                    let bar = mainWindow(at: CGPoint(x: x, y: y), sidebar: sidebar)
                    let down = bar.grips(to: target, clearOf: [alert])
                    XCTAssertFalse(down.isEmpty, "\(place): no grip")
                    assertClear(down, of: bar, to: target, place)

                    let moved = mainWindow(at: CGPoint(x: x, y: target), sidebar: sidebar)
                    let back = moved.grips(to: y, clearOf: [alert])
                    XCTAssertFalse(back.isEmpty, "\(place): no grip on the way back")
                    assertClear(back, of: moved, to: y, "\(place), on the way back")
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
