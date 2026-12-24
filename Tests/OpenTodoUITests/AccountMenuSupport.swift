import XCTest

#if os(iOS)
/// The account menu of iPhone and iPad (`AccountMenuItems`): in every tab's bar, and above the
/// sidebar's lists in the regular-width layout. With one server and one workspace the same
/// control opens Settings.
extension XCTestCase {
    /// The account control on screen. Its label names the open server and workspace.
    @MainActor
    func accountButton(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "account-button").firstMatch
    }

    /// Opens the account menu.
    /// - Parameter name: What the control must say first, such as "Beta": a server that is
    ///   still opening keeps the previous one's name for a moment.
    @MainActor
    @discardableResult
    func openAccountMenu(
        naming name: String? = nil, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        let button = accountButton(in: app)
        let isReady = waitUntil("The account menu can be opened", in: app, timeout: 12, file: file, line: line) {
            button.exists && button.isHittable && (name.map(button.label.contains) ?? true)
        }
        guard isReady else { return false }
        button.tap()
        // The menu covers the control. Its last item isn't made yet where the menu scrolls.
        let settings = accountMenuItem("account-settings", in: app)
        return waitUntil("The account menu opens", in: app, file: file, line: line) {
            settings.exists || !button.isHittable
        }
    }

    /// An item of the open account menu. iOS drops the identifiers of actions with a second
    /// line; for those match the label.
    @MainActor
    func accountMenuItem(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Flips a switch of the sidebar's editor. Its row is one control, where a plain toggle
    /// has a switch inside its row.
    @MainActor
    func flipEditorSwitch(
        _ identifier: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let toggle = app.switches[identifier].firstMatch
        waitUntil("The editor opens", in: app, file: file, line: line) { app.switches.firstMatch.exists }
        // The editor can be longer than its sheet. Dragging one of its rows moves the editor.
        for _ in 0..<6 where !(toggle.exists && toggle.isHittable) {
            app.switches.allElementsBoundByIndex.last { $0.isHittable }?.swipeUp(velocity: .slow)
        }
        guard waitForStableControl(toggle, "The editor has \(identifier)", in: app, file: file, line: line)
        else { return }
        let value = toggle.value as? String
        let control = toggle.switches.firstMatch
        (control.exists && control.isHittable ? control : toggle).tap()
        waitUntil("\(identifier) changes", in: app, file: file, line: line) { toggle.value as? String != value }
    }

    /// Combined Lists from the account menu.
    @MainActor
    @discardableResult
    func openCombinedLists(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard openAccountMenu(in: app, file: file, line: line) else { return false }
        let lists = accountMenuItem("combined-lists", in: app)
        guard reachAccountMenuItem(lists, "Combined Lists", in: app, file: file, line: line) else { return false }
        lists.tap()
        return true
    }

    /// A long menu, or one at an accessibility text size, scrolls. iOS builds an open menu again
    /// when what can be chosen changes, for example when another server's workspaces become
    /// known; it is back at its first item then.
    @MainActor
    @discardableResult
    func reachAccountMenuItem(
        _ item: XCUIElement, _ name: String, in app: XCUIApplication, file: StaticString = #filePath,
        line: UInt = #line
    ) -> Bool {
        let rows = app.collectionViews.firstMatch
        for _ in 0..<6 where !(item.exists && item.isHittable) {
            guard rows.exists else { break }
            rows.swipeUp(velocity: .slow)
        }
        var previous: CGRect?
        return waitUntil("\(name) can be chosen in the account menu", in: app, file: file, line: line) {
            guard item.exists, item.isHittable else {
                previous = nil
                if rows.exists { rows.swipeUp(velocity: .slow) }
                return false
            }
            let frame = item.frame
            defer { previous = frame }
            return item.isEnabled && !frame.isEmpty && frame == previous
        }
    }

    /// A count changes by itself, as in a sync, while the menu is open and scrolled to its end:
    /// the menu stays where it is, its choices work, and it has the new count the next time.
    ///
    /// Needs `--switching-fixture --two-workspaces --growing-alpha-inbox` and a text size at which
    /// the menu scrolls.
    @MainActor
    func checkOpenAccountMenuKeepsItsPlace(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        func personal(_ count: String) -> XCUIElement {
            app.buttons.matching(
                NSPredicate(format: "label BEGINSWITH 'Alpha · Personal' AND label CONTAINS %@", count)
            ).firstMatch
        }
        guard openAccountMenu(naming: "Alpha", in: app, file: file, line: line) else { return }
        waitUntil("The Inbox is empty", in: app, file: file, line: line) { personal("0 in Inbox").exists }
        let settings = accountMenuItem("account-settings", in: app)
        XCTAssertFalse(settings.exists && settings.isHittable, "The menu has to scroll", file: file, line: line)
        guard reachAccountMenuItem(settings, "Settings", in: app, file: file, line: line) else { return }
        let place = settings.frame
        for _ in 0..<2 {
            let added = XCTDarwinNotificationExpectation(notificationName: "dayline.fixture.alpha-task-added")
            CFNotificationCenterPostNotification(
                CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName("dayline.fixture.add-alpha-task" as CFString), nil, nil, true)
            XCTAssertEqual(
                XCTWaiter.wait(for: [added], timeout: UIWait.timeout), .completed, "Alpha has another task",
                file: file, line: line)
            // iOS would have made the menu again long before.
            let end = Date().addingTimeInterval(2)
            while Date() < end {
                guard settings.exists, settings.frame == place else {
                    let screenshot = XCTAttachment(screenshot: app.screenshot())
                    screenshot.name = "The menu moved"
                    add(screenshot)
                    return XCTFail("The open menu left its place when a count changed", file: file, line: line)
                }
                RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            }
        }
        settings.tap()
        let close = app.buttons["settings-close"].firstMatch
        guard waitForStableControl(close, "The menu opens Settings", in: app, file: file, line: line) else { return }
        close.tap()
        waitUntil("Settings closes", in: app, file: file, line: line) { !close.exists }
        guard openAccountMenu(naming: "Alpha", in: app, file: file, line: line) else { return }
        waitUntil("The menu has the new count", in: app, file: file, line: line) { personal("2 in Inbox").exists }
    }

    /// Chooses a workspace of the `workspaces` fixtures in the account menu and waits for the
    /// menu to close. The caller checks the lists, which show whether the switch happened.
    @MainActor
    func switchWorkspace(
        to id: String, named name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard openAccountMenu(in: app, file: file, line: line) else { return }
        // With one server the control is called "Team, account and server" once Team is open.
        let item = app.buttons.matching(
            NSPredicate(
                format: "identifier == %@ OR (label BEGINSWITH %@ AND identifier != 'account-button')",
                "workspace-fixture-en-workspace-\(id)", "\(name),")
        ).firstMatch
        guard waitForStableControl(item, "The menu lists \(name)", in: app, file: file, line: line) else { return }
        item.tap()
        waitUntil("The menu closes after choosing \(name)", in: app, file: file, line: line) { !item.exists }
    }
}
#endif
