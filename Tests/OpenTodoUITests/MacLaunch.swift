#if os(macOS)
import AppKit
import XCTest

/// The Mac UI tests' launch: ``AppLaunchArguments`` (every `-key value` default first, the
/// bare flags such as `--fixtures` and `--show-sign-in` last, issue #160) plus one fresh
/// window.
///
/// At launch AppKit reads the arguments as `-key value` pairs and takes every argument
/// left over as a file to open. A bare flag counts as a key and takes the next argument
/// as its value: `--fixtures -AppleLanguages (en) …` leaves `(en)` over. The app is then
/// launched to open a file instead of plainly, and SwiftUI opens no window for the
/// `WindowGroup`: the app has its menu bar and no window, XCUITest reports it as
/// disabled and not in the foreground, and the first wait for a row times out. Flags
/// after the last pair leave nothing over. (Foundation's `UserDefaults` pairs the
/// arguments differently and still reads `-AppleLanguages (en)`, so only the window is
/// missing.) On iPhone UIKit opens no files from the arguments, so the iPhone tests are
/// not affected.
enum MacLaunchArguments {
    /// One fresh window, whatever an earlier run left behind (with the shared defaults
    /// and `OpenTodoResetNavigation`, ``AppLaunchArguments``).
    static let standardDefaults: KeyValuePairs<String, String> = [
        "ApplePersistenceIgnoreState": "YES"
    ]
}

extension XCUIApplication {
    /// Launches the Mac app with
    /// ``XCUIApplication/launchWithFixtures(defaults:flags:resetsNavigation:keepsTransientUI:)``
    /// (so on fixture data, with transient UI kept a minute; `--fixtures` and
    /// `--transient-ui-seconds` last with the other flags) and
    /// ``MacLaunchArguments/standardDefaults``, brings it to the front and, unless
    /// `waitsForWindow` is `false`, waits for its main window, so a launch without one fails
    /// here with that reason instead of at the test's first wait for a row.
    @MainActor
    @discardableResult
    static func launchMac(
        defaults: KeyValuePairs<String, String> = [:], flags: [String] = [], resetsNavigation: Bool = true,
        waitsForWindow: Bool = true, file: StaticString = #filePath, line: UInt = #line
    ) -> XCUIApplication {
        let app = launchWithFixtures(
            defaultPairs: Array(MacLaunchArguments.standardDefaults) + Array(defaults), flags: flags,
            resetsNavigation: resetsNavigation)
        app.activate()
        if waitsForWindow {
            XCTAssertTrue(
                app.windows.firstMatch.waitForExistence(timeout: 10),
                "The main window opens (issue #160: arguments \(app.launchArguments))", file: file, line: line)
        }
        return app
    }
}

extension XCUIApplication {
    /// Presses a key in the app (issue #386): as `typeKey`, but sent through the app's
    /// first window instead of the application element.
    ///
    /// Every key press of the Mac UI tests went to the application element. To post the
    /// event XCUITest looks up the display that holds the element's frame
    /// (`-[XCElementSnapshot displayID]`), and on the QA Mac's display setup that lookup
    /// aborted the test runner inside SkyLight (`SLSGetDisplaysWithRect`) in four tests,
    /// while the same tests passed on the CI Mac. A window has a frame on a display; the
    /// application element's frame is whatever the system reports for the whole app. The
    /// key reaches the app's key window either way, also while a sheet, a popover or the
    /// Quick Entry panel is open. Without a window (a launch that opens none) the key goes
    /// to the application element as before.
    ///
    /// `typeText` stays on the application element: XCUITest wants the element it types
    /// into, or one inside it, to have the keyboard focus, which a window behind a sheet
    /// has not.
    @MainActor
    func pressKey(_ key: String, modifierFlags: XCUIElement.KeyModifierFlags) {
        keyTarget.typeKey(key, modifierFlags: modifierFlags)
    }

    /// The same for a named key (Return, Escape, an arrow).
    @MainActor
    func pressKey(_ key: XCUIKeyboardKey, modifierFlags: XCUIElement.KeyModifierFlags) {
        keyTarget.typeKey(key, modifierFlags: modifierFlags)
    }

    /// The element key presses are sent through: an open panel (the Quick Entry panel,
    /// which XCUITest reports as a dialog), else the first window with a frame, else the
    /// application. A key sent through the main window while the panel is open makes
    /// XCUITest take the panel for an interrupting dialog: its interruption monitor then
    /// clicks one of the panel's buttons (Cancel) instead of pressing the key.
    @MainActor
    private var keyTarget: XCUIElement {
        let panel = dialogs.firstMatch
        if panel.exists, !panel.frame.isEmpty { return panel }
        let window = windows.firstMatch
        return window.exists && !window.frame.isEmpty ? window : self
    }
}

extension XCTestCase {
    /// View › Favorites › Launch of `server` with key presses only. Favorites have no shortcut of
    /// their own, so without the sidebar the way there is ⌃F2, the system's "Move focus to the
    /// menu bar". Each step waits for the highlight, so Return runs no other command.
    ///
    /// Also for tests that only need the other server. With the pointer, `hover()` on Favorites
    /// doesn't say whether its submenu opened, and the row in it `exists` while it is closed.
    /// `click()` on that row then waits for a menu that never opens, three times 10 s.
    @MainActor
    func openFavoriteFromMenuBar(
        on server: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        func waitForHighlight(_ item: XCUIElement, _ what: String) {
            waitUntil(what, in: app, file: file, line: line) { item.exists && item.isSelected }
        }
        let menus = app.menuBars.menuBarItems
        // F2 (`NSF2FunctionKey`). A keyboard sets fn with every function key, and the system's
        // shortcut is stored with it.
        app.pressKey("\u{F705}", modifierFlags: [.control, .function])
        waitForHighlight(
            menus["Apple"].firstMatch,
            "⌃F2 goes to the menu bar (System Settings › Keyboard › Keyboard Shortcuts › Keyboard)")
        // Dayline, File, Edit, View
        for _ in 0..<4 { app.pressKey(.rightArrow, modifierFlags: []) }
        waitForHighlight(menus["View"].firstMatch, "→ goes on to View")

        app.pressKey(.downArrow, modifierFlags: [])  // Opens the menu.
        app.pressKey("f", modifierFlags: [])
        waitForHighlight(app.menuItems["Favorites"].firstMatch, "F goes to Favorites in the open menu")
        app.pressKey(.rightArrow, modifierFlags: [])
        // The fixture pins Alpha's project first.
        waitForHighlight(app.menuItems["Launch · Alpha"].firstMatch, "→ opens Favorites on its first row")
        if server != "Alpha" {
            app.pressKey(.downArrow, modifierFlags: [])
            waitForHighlight(app.menuItems["Launch · " + server].firstMatch, "↓ goes on to \(server)")
        }
        app.pressKey(.return, modifierFlags: [])
    }

    /// Drags `window` below an alert of the system that covers part of it; does nothing
    /// without one.
    ///
    /// macOS shows its own alerts (a permission, a warning about another app) in the middle
    /// of the screen, above every app and until someone answers them. XCUITest types past
    /// them, but a click at a covered point lands on the alert: Quick Entry's Discard and
    /// two tabs of Settings were under one, and four tests failed in one run because of
    /// it. A test must not answer an alert it doesn't know, so the window moves instead,
    /// as a user would move it. If it can't get clear, the test fails here and says why.
    @MainActor
    func moveClearOfSystemAlert(
        _ window: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let frame = window.frame
        let alerts = systemAlertFrames().filter { $0.intersects(frame) }
        guard !alerts.isEmpty else { return }
        let alert = alerts.reduce(CGRect.null) { $0.union($1) }

        dragWindow(window, toY: alert.maxY + 20, in: app, file: file, line: line) {
            !$0.intersects(alert)
        }
    }

    /// Drags `window` up or down by its title bar until its top edge is at `target`.
    ///
    /// Before each attempt it reads where the title bar has room now (``MacTitleBar``): beside
    /// the window's controls, which would keep the drag for themselves, and with the entire
    /// path, also when moving back, beside the system's alerts. Without such a place nothing
    /// is dragged and the test fails here.
    @MainActor
    func dragWindow(
        _ window: XCUIElement, toY target: CGFloat, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line, reached: (CGRect) -> Bool
    ) {
        let initial = window.frame
        // The borderless Quick Entry panel has no title bar. It moves by its background.
        let isPanel = window.elementType == .dialog
        var controls: [CGRect] = []
        func grips(of frame: CGRect) -> [CGFloat] {
            if isPanel { return [100, frame.width / 2, frame.width - 30, 30].filter { $0 > 0 && $0 < frame.width } }
            // A title bar that can't be read is not an empty one: no grip then.
            guard let found = titleBarControls(of: window) else { return [] }
            controls = found
            return MacTitleBar(window: frame, controls: found).grips(to: target, clearOf: systemAlertFrames())
        }

        var dragged: [CGFloat] = []
        var tried: [CGFloat] = []
        var corrections = 2
        while true {
            let frame = window.frame
            if reached(frame) { return }
            guard tried.count < 9,
                let x = grips(of: frame).first(where: { grip in !tried.contains { abs($0 - grip) < 8 } })
            else { break }
            tried.append(x)
            let path = MacTitleBar.path(of: frame, at: x, to: target)
            guard !systemAlertFrames().contains(where: { $0.intersects(path) }) else { continue }
            let start = window.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: x, dy: MacTitleBar.gripDepth))
            let end = start.withOffset(CGVector(dx: 0, dy: target - frame.minY))
            print("Moving Dayline window from \(frame) to y=\(target) at offset \(x)")
            dragged.append(x)
            start.click(forDuration: 0.2, thenDragTo: end)
            // A drag can stop a few points short, leaving the edge of Quick Entry
            // under the alert. Recheck the path before using a working grip again.
            let moved = window.frame
            if reached(moved) { return }
            if abs(moved.minY - target) < abs(frame.minY - target), corrections > 0 {
                corrections -= 1
                tried.removeLast()
            }
        }
        // Dayline's own controls only, so that a failure says what the grips were chosen from.
        let taken = controls.map { "\(Int($0.minX - initial.minX))–\(Int($0.maxX - initial.minX))" }
            .joined(separator: ", ")
        guard !dragged.isEmpty else {
            XCTFail(
                "No clear drag path from \(initial) to y=\(target), title bar controls at \(taken)",
                file: file, line: line)
            return
        }
        waitUntil(
            "Dayline window at \(window.frame) reaches y=\(target) from \(initial), dragged at \(dragged), "
                + "title bar controls at \(taken)",
            in: app, file: file, line: line
        ) {
            reached(window.frame)
        }
    }

    /// The frames of everything in the title bar of `window` that takes a drag for itself: the
    /// window's buttons, what is in its toolbar, and the dividers between its columns, which
    /// go on through the title bar. The title itself is no control, and a list that scrolls
    /// under the toolbar isn't in it. `nil` when it can't be read, or has not even the
    /// window's buttons.
    @MainActor
    private func titleBarControls(of window: XCUIElement) -> [CGRect]? {
        guard let tree = try? window.snapshot() else { return nil }
        var controls = tree.children.filter { $0.elementType == .button }.map(\.frame)
        var dividers: [CGRect] = []
        var bottom = controls.map(\.maxY).max() ?? tree.frame.minY

        var pending = tree.children.map { (node: $0, isInToolbar: false) }
        while let (node, isInToolbar) = pending.popLast() {
            let isToolbar = node.elementType == .toolbar
            if isToolbar { bottom = max(bottom, node.frame.maxY) }
            // A group only holds the control, with some space around it.
            let isHolder = [.toolbar, .group, .other].contains(node.elementType) && !node.children.isEmpty
            if isInToolbar, !isHolder { controls.append(node.frame) }
            if node.elementType == .splitter, node.frame.height > node.frame.width { dividers.append(node.frame) }
            pending.append(contentsOf: node.children.map { ($0, isInToolbar || isToolbar) })
        }
        for divider in dividers where divider.minY <= bottom + 1 {
            let top = tree.frame.minY
            controls.append(CGRect(x: divider.minX, y: top, width: divider.width, height: divider.maxY - top))
        }
        controls.removeAll(where: \.isEmpty)
        return controls.isEmpty ? nil : controls
    }

    /// The alerts of the system on screen. Their process and frame are in the window list
    /// for everyone; their text would need Screen Recording permission and isn't read.
    @MainActor
    private func systemAlertFrames() -> [CGRect] {
        let owners = Set(
            ["com.apple.UserNotificationCenter", "com.apple.SecurityAgent"]
                .flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
                .map { Int($0.processIdentifier) })
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { info in
            guard let owner = info[kCGWindowOwnerPID as String] as? Int, owners.contains(owner),
                let bounds = info[kCGWindowBounds as String] as? [String: Any]
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
    }
}
#endif
