import XCTest

#if os(iOS)
/// Settings on iPhone (WP-42), on the English fixture data: the account button opens the
/// sheet; the accent and the Weekend day change and stay after a relaunch; the When
/// picker's Weekend follows the chosen day.
final class SettingsTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// The app follows the preferred language independently of the region (issue #80).
    @MainActor
    func testSimplifiedChineseInTodaySettingsAndEditor() {
        let app = XCUIApplication.launchWithFixtures(defaults: [
            "AppleLanguages": "(zh-Hans)", "AppleLocale": "zh_Hans_CN",
            "OpenTodoResetSettings": "YES", "OpenTodoStubPermissions": "YES",
        ])
        XCTAssertTrue(app.staticTexts["今天"].firstMatch.waitForExistence(timeout: 12))
        openSettings(in: app)
        let appearance = app.buttons["settings-page-appearance"].firstMatch
        XCTAssertTrue(appearance.waitForExistence(timeout: 5))
        XCTAssertTrue(appearance.label.contains("外观"))
        app.buttons["settings-close"].firstMatch.tap()
        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()
        let subtask = element("task-detail-add-subtask", in: app)
        XCTAssertTrue(subtask.waitForExistence(timeout: 8))
        XCTAssertTrue(subtask.label.contains("添加子任务") || subtask.placeholderValue == "添加子任务")
    }

    @MainActor
    func testCancellingAddServerKeepsTheRenamedAccount() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoResetSettings": "YES", "OpenTodoStubPermissions": "YES"],
            flags: ["--switching-fixture"])
        openSettings(in: app)
        open(page: "account", in: app)
        let alpha = serverRow("Alpha", in: app)
        let beta = serverRow("Beta", in: app)
        guard waitForStableControl(alpha, "Alpha has a row", in: app) else { return }
        XCTAssertTrue(alpha.label.contains("Currently Open"), alpha.label)
        alpha.tap()
        let field = app.textFields["settings-server-name"].firstMatch
        guard waitForStableControl(field, "Alpha's name can be changed", in: app) else { return }
        field.tap()
        field.typeText("Library\n")
        goBack(in: app)
        let renamed = serverRow("Library", in: app)
        guard waitUntil("Alpha has a local name", in: app, { renamed.exists }) else { return }

        let add = app.buttons["settings-add-server"].firstMatch
        if !add.isHittable { renamed.swipeUp(velocity: .slow) }
        guard waitForStableControl(add, "Add Server is available", in: app) else { return }
        add.tap()
        let address = app.textFields["signIn.server"].firstMatch
        XCTAssertTrue(address.waitForPresence(timeout: 8))
        address.tap()
        address.typeText("unused.example.test")
        app.buttons["signIn.cancel"].firstMatch.tap()
        XCTAssertTrue(renamed.waitForPresence(timeout: 8))
        XCTAssertTrue(renamed.label.contains("Currently Open"), renamed.label)
        XCTAssertFalse(alpha.exists)
        XCTAssertTrue(beta.exists)
        XCTAssertTrue(beta.label.contains("Signed in"), beta.label)
        XCTAssertEqual(serverRows(in: app).count, 2)
    }

    /// A signed-in server in Settings › Account & Server, by the name this device gives it.
    @MainActor
    private func serverRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        serverRows(in: app).matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    }

    /// None with a single server, whose details are on the page itself.
    @MainActor
    private func serverRows(in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'settings-server-'"))
    }

    /// A duplicate sign-in must not create another copy. After signing out of Beta
    /// once, only Alpha should remain. Signing out of Alpha ends the session.
    @MainActor
    func testExpiredTokenThenRenewalAndLastSignOut() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoResetSettings": "YES", "OpenTodoStubPermissions": "YES"],
            flags: ["--switching-fixture", "--enrol-server"])
        // On the sign-in after signing out, which names no server of its own.
        let picker = app.buttons["server-switcher"].firstMatch
        let beta = serverRow("Beta", in: app)
        let close = app.buttons["settings-close"].firstMatch
        let signIn = app.textFields["signIn.server"].firstMatch
        let start = app.buttons["signIn.start"].firstMatch
        let add = app.buttons["settings-add-server"].firstMatch

        func accountPage() {
            if !close.exists { openSettings(in: app) }
            if !add.exists { open(page: "account", in: app) }
        }

        func signOut() {
            let button = app.buttons["settings-sign-out"].firstMatch
            if !button.isHittable { app.swipeUp(velocity: .slow) }
            guard waitForStableControl(button, "Can sign out", in: app) else { return }
            button.tap()
            let confirm = app.buttons["signOut.confirm"].firstMatch
            XCTAssertTrue(confirm.waitForPresence(timeout: 8))
            confirm.tap()
            XCTAssertTrue(signIn.waitForPresence(timeout: 12))
        }

        for first in [true, false] {
            accountPage()
            if !add.isHittable { app.swipeUp(velocity: .slow) }
            guard waitForStableControl(add, "Can add a server", in: app) else { return }
            add.tap()
            app.enterServer("beta.example.test")
            if first {
                app.enterAPIToken("ot_expired-fixture")
                XCTAssertTrue(
                    app.element(containing: "Your OpenTodo token is no longer valid").waitForExistence(timeout: 10))
                XCTAssertFalse(start.exists)
                app.buttons["signIn.cancel"].firstMatch.tap()
                XCTAssertTrue(add.waitForPresence(timeout: 8))
                XCTAssertEqual(serverRows(in: app).count, 0)
                add.tap()
                app.enterServer("beta.example.test")
            }
            app.enterAPIToken(first ? "ot_first-fixture" : "ot_renewed-fixture")
            XCTAssertTrue(start.waitForPresence(timeout: 10))
            start.tap()
            XCTAssertTrue(start.waitForNonExistence(timeout: 10))
            accountPage()
            guard
                waitUntil(
                    "Beta is the active server", in: app,
                    { beta.exists && beta.label.contains("Currently Open") })
            else { return }
            XCTAssertEqual(serverRows(in: app).count, 2)
        }
        guard waitForStableControl(beta, "Beta has a row", in: app) else { return }
        beta.tap()
        signOut()
        guard waitForStableControl(picker, "Can return to Alpha after deletion", in: app) else { return }
        picker.tap()
        let alpha = app.descendants(matching: .any)["server-choice-switch-qa-Alpha"].firstMatch
        XCTAssertTrue(alpha.waitForPresence(timeout: 8))
        alpha.tap()
        XCTAssertTrue(signIn.waitForNonExistence(timeout: 10))
        accountPage()
        XCTAssertTrue(add.waitForPresence(timeout: 8))
        XCTAssertEqual(serverRows(in: app).count, 0)
        signOut()
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(app.buttons["account-button"].firstMatch.exists)
    }

    @MainActor
    func testTextSizePreviewPersistsAndResets() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "appearance", in: app)
        let slider = app.sliders["settings-text-size"].firstMatch
        XCTAssertTrue(slider.waitForExistence(timeout: 5))
        let preview = element("settings-text-size-preview", in: app)
        let baseline = preview.frame.height
        slider.adjust(toNormalizedSliderPosition: 1)
        let enlarged = preview.frame.height
        XCTAssertGreaterThan(enlarged, baseline)

        app.terminate()
        let relaunched = launch(resettingSettings: false)
        openSettings(in: relaunched)
        open(page: "appearance", in: relaunched)
        let restored = element("settings-text-size-preview", in: relaunched)
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertEqual(restored.frame.height, enlarged, accuracy: 1)
        relaunched.buttons["settings-text-size-reset"].firstMatch.tap()
        XCTAssertEqual(restored.frame.height, baseline, accuracy: 1)
    }

    @MainActor
    func testChangeAccentFromTheAccountButton() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)

        XCTAssertTrue(app.buttons["settings-page-sync"].exists, "Settings lists its pages")
        XCTAssertFalse(app.buttons["settings-sign-out"].exists, "Sign Out is on Account & Server, not here")

        open(page: "appearance", in: app)
        waitForAccent("iris", in: app)
        let ocean = app.buttons["settings-accent-ocean"].firstMatch
        waitUntil("Ocean can be tapped", in: app) { ocean.isHittable && ocean.isEnabled }
        ocean.tap()
        waitForAccent("ocean", in: app)

        // Follow the normal app-switcher lifecycle before killing the process.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
            "The app went to the background")
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        let relaunched = launch(resettingSettings: false)
        openSettings(in: relaunched)
        open(page: "appearance", in: relaunched)
        waitForAccent("ocean", in: relaunched)
    }

    /// The page can still be navigating after the tap. Both buttons and their
    /// selection traits must come from the same accessibility tree.
    @MainActor
    private func waitForAccent(
        _ choice: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        waitForScreen("Only \(choice) is selected in Appearance", in: app, file: file, line: line) { screen in
            guard let iris = screen["settings-accent-iris"], let ocean = screen["settings-accent-ocean"] else {
                return false
            }
            return iris.isSelected == (choice == "iris") && ocean.isSelected == (choice == "ocean")
        }
    }

    @MainActor
    func testQuickAddRecognitionPersistsAcrossRelaunch() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "quickAdd", in: app)
        let identifier = "settings-quick-add-recognition"
        let row = element(identifier, in: app)
        waitForScreen("Quick Add recognition starts enabled", in: app) { screen in
            screen[identifier]?.value as? String == "1"
        }
        let control = row.switches.firstMatch
        waitUntil("The recognition switch is ready to tap", in: app) {
            control.exists && control.isEnabled && control.isHittable
        }
        control.tap()
        waitForScreen("Quick Add recognition turns off", in: app) { screen in
            screen[identifier]?.value as? String == "0"
        }

        app.terminate()
        let relaunched = launch(resettingSettings: false)
        openSettings(in: relaunched)
        open(page: "quickAdd", in: relaunched)
        waitForScreen("Quick Add recognition stays off after relaunch", in: relaunched) { screen in
            screen[identifier]?.value as? String == "0"
        }
    }

    /// Without the Undo button the accessory still says what happened, and ⌘Z still undoes it
    /// (issue #135). The choice stays after a relaunch.
    @MainActor
    func testUndoButtonCanBeTurnedOff() {
        // The choice stays on the device, also when this test fails. The next ones need the button.
        addTeardownBlock { @MainActor in
            XCUIApplication.launchWithFixtures(defaults: ["OpenTodoResetSettings": "YES"]).terminate()
        }
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "appearance", in: app)
        let identifier = "settings-undo-button"
        let toggle = element(identifier, in: app)
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { app.swipeUp() }
        waitForScreen("The Undo button starts on", in: app) { $0[identifier]?.value as? String == "1" }
        let control = toggle.switches.firstMatch
        guard waitForStableControl(control, "The switch settles after scrolling", in: app) else { return }
        control.tap()
        waitForScreen("The Undo button is off", in: app) { $0[identifier]?.value as? String == "0" }

        app.terminate()
        let relaunched = launch(resettingSettings: false)
        let row = element("task-row-fixture-en-call-plumber", in: relaunched)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()
        waitForScreen("The status shows beside Add task, without Undo", in: relaunched) { screen in
            screen["task-row-fixture-en-call-plumber"] == nil && screen["undo-button"] == nil
                && screen["undo-status-message"]?.label.hasPrefix("Completed: ") == true
                && screen["quick-add-open"] != nil
        }
        typeShortcut("z", modifierFlags: .command, in: relaunched)
        waitForScreen("Command-Z still undoes the change", in: relaunched) { screen in
            screen["task-row-fixture-en-call-plumber"] != nil && screen["redo-button"] == nil
        }
    }

    @MainActor
    func testSidebarStylePersistsAcrossRelaunch() {
        func checkStyle(_ name: String, in app: XCUIApplication, line: UInt = #line) {
            // Read all three traits together after the lazy list settles.
            waitForScreen("Only \(name) is selected in Sidebar icons", in: app, line: line) { screen in
                ["clear", "color", "compact"].allSatisfy { style in
                    screen["settings-sidebar-\(style)"]?.isSelected == (style == name)
                }
            }
        }

        func appearance(reset: Bool) -> XCUIApplication {
            let app = launch(resettingSettings: reset)
            openSettings(in: app)
            open(page: "appearance", in: app)
            let ocean = app.buttons["settings-accent-ocean"].firstMatch
            guard waitForStableControl(ocean, "Appearance is ready to scroll", in: app) else { return app }
            let compact = app.buttons["settings-sidebar-compact"].firstMatch
            if !compact.exists || !compact.isHittable { ocean.swipeUp() }
            return app
        }

        func choose(_ name: String, in app: XCUIApplication) {
            let option = app.buttons["settings-sidebar-\(name)"].firstMatch
            guard waitForStableControl(option, "Sidebar style \(name) is tappable", in: app) else { return }
            option.tap()
            checkStyle(name, in: app)
        }

        let app = appearance(reset: true)
        checkStyle("clear", in: app)
        choose("color", in: app)
        choose("compact", in: app)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10))
        let again = appearance(reset: false)
        checkStyle("compact", in: again)
        choose("clear", in: again)
    }

    @MainActor
    func testWeekendDayPersistsAcrossRelaunch() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "planning", in: app)

        let saturday = weekendDay(7, named: "Saturday", in: app)
        let sunday = weekendDay(1, named: "Sunday", in: app)
        XCTAssertTrue(saturday.waitForExistence(timeout: 5))
        XCTAssertTrue(saturday.isSelected, "Weekend is Saturday by default")
        XCTAssertEqual(saturday.label, "Saturday")

        sunday.tap()
        XCTAssertTrue(wait(forSelected: sunday), "Sunday is chosen")
        XCTAssertFalse(saturday.isSelected)

        app.terminate()
        let relaunched = launch(resettingSettings: false)
        openSettings(in: relaunched)
        open(page: "planning", in: relaunched)
        let sundayAgain = weekendDay(1, named: "Sunday", in: relaunched)
        XCTAssertTrue(sundayAgain.waitForExistence(timeout: 5))
        XCTAssertTrue(sundayAgain.isSelected, "Sunday is still the Weekend day after a relaunch")
        XCTAssertFalse(weekendDay(7, named: "Saturday", in: relaunched).isSelected)

        // The When picker's Weekend now names Sunday.
        relaunched.buttons["settings-close"].firstMatch.tap()
        let row = element("task-row-fixture-en-renew-passport", in: relaunched)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeLeft()
        var schedule = relaunched.buttons["row-action-schedule"].firstMatch
        if !schedule.waitForExistence(timeout: 2) {
            // Swipe actions can drop the identifier.
            schedule = relaunched.buttons["Schedule"].firstMatch
        }
        XCTAssertTrue(schedule.waitForPresence(timeout: 5))
        schedule.tap()
        // "Never two for one day": on a Saturday Tomorrow already names Sunday, and on a
        // Sunday Today does, so the picker leaves Weekend out then (issues #388, #406;
        // WhenPlannerTests.chosenWeekendDayIsNotADuplicate). Read from the sheet, not from
        // the clock: the app's day begins at the account's day start.
        let today = relaunched.buttons["when-choice-today"].firstMatch
        XCTAssertTrue(today.waitForExistence(timeout: 5), "The When sheet is open")
        let tomorrow = relaunched.buttons["when-choice-tomorrow"].firstMatch
        XCTAssertTrue(tomorrow.exists)
        let weekend = relaunched.buttons["when-choice-weekend"].firstMatch
        let earlier = [today, tomorrow].filter { $0.label.contains("Sunday") }
        if earlier.isEmpty {
            XCTAssertTrue(weekend.waitForExistence(timeout: 5), "Weekend is offered when no earlier choice is Sunday")
            XCTAssertTrue(weekend.label.contains("Sunday"), "Weekend moves to Sunday: \(weekend.label)")
        } else {
            XCTAssertEqual(earlier.count, 1, "One choice names Sunday")
            XCTAssertFalse(
                weekend.exists, "\(earlier[0].label) is the one choice for Sunday; no second Weekend choice")
        }
    }

    /// "Complete subtasks with parent" (issue #148) on Today & Upcoming: on by default, as
    /// in the web app, and a tap turns it off (the account's choice, written through the
    /// repository; the fixture repository keeps it for this run).
    @MainActor
    func testCompleteSubtasksWithParentIsOnAndTurnsOff() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "planning", in: app)
        let row = element("settings-complete-subtasks", in: app)
        XCTAssertTrue(row.waitForExistence(timeout: 5), "Today & Upcoming has the subtasks switch")
        if !row.isHittable { row.swipeUp() }
        XCTAssertEqual(row.value as? String, "1", "Subtasks are completed with their parent by default")
        let control = row.switches.firstMatch
        waitUntil("The row holds a tappable subtasks switch", in: app) {
            control.exists && control.isEnabled && control.isHittable
        }
        control.tap()
        waitForScreen("The subtasks switch turns off", in: app) { screen in
            screen["settings-complete-subtasks"]?.value as? String == "0"
        }
    }

    @MainActor
    func testNotificationsAreOffByDefault() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "notifications", in: app)
        let reminders = element("settings-reminders", in: app)
        XCTAssertTrue(reminders.waitForExistence(timeout: 5), "The Notifications page has the reminders switch")
        XCTAssertEqual(reminders.value as? String, "0", "Reminders are off by default")
        let titles = element("settings-reminder-titles", in: app)
        XCTAssertTrue(titles.exists)
        // Task titles start on for a new install and as they were for one used before
        // (TestFlight feedback TF-2b, tested in OpenTodoFeatures): the simulator's history
        // decides, so their value is not checked here. Titles also apply to shared-task and
        // location notifications (December 2026 audit).
        XCTAssertTrue(titles.isEnabled, "Task titles can be changed with reminders off")
        // Issue #44: opt-in, and only for time reminders.
        let timeSensitive = element("settings-reminder-time-sensitive", in: app)
        for _ in 0..<3 where !timeSensitive.exists { titles.swipeUp() }
        XCTAssertTrue(timeSensitive.waitForExistence(timeout: 2), "The Notifications page has Time Sensitive")
        XCTAssertEqual(timeSensitive.value as? String, "0", "Time Sensitive is off by default")
        XCTAssertFalse(timeSensitive.isEnabled, "Time Sensitive needs reminders to be on")
    }

    /// Location reminders (WP-46): off by default; turning them on explains first and asks
    /// nothing until Continue; Not Now leaves them off. The system's questions are not
    /// answered here (they belong to the owner's device check).
    @MainActor
    func testLocationRemindersExplainBeforeAsking() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "notifications", in: app)
        let reminders = element("settings-reminders", in: app)
        XCTAssertTrue(reminders.waitForExistence(timeout: 5), "The Notifications page is open")
        // Below the fold on small screens, where the list may not have made the row yet.
        let location = element("settings-location-reminders", in: app)
        for _ in 0..<3 where !location.exists || !location.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(location.waitForExistence(timeout: 5), "The Notifications page has Location Reminders")
        XCTAssertEqual(location.value as? String, "0", "Location reminders are off by default")
        XCTAssertTrue(element("settings-location-status", in: app).exists, "The setting says what it does")

        turnOn(location, in: app)
        let notNow = app.buttons["location-explanation-not-now"].firstMatch
        waitUntil("Turning on location reminders shows the explanation before asking", in: app) {
            notNow.exists && notNow.isHittable
        }
        XCTAssertTrue(app.buttons["location-explanation-continue"].firstMatch.exists)
        notNow.tap()
        waitUntil("Not Now closes the explanation and returns to Settings", in: app) {
            !notNow.exists && location.exists
        }
        XCTAssertEqual(location.value as? String, "0", "Not Now leaves them off")
    }

    @MainActor
    func testPrivacySaysTheLocationStaysOnThePhone() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "privacy", in: app)
        XCTAssertTrue(element("settings-privacy-location", in: app).waitForExistence(timeout: 5))
    }

    /// The link to the privacy policy is offered, not opened: UI tests use no network.
    @MainActor
    func testPrivacyPolicyLinkIsOnThePrivacyPage() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "privacy", in: app)
        let location = element("settings-privacy-location", in: app)
        XCTAssertTrue(location.waitForExistence(timeout: 5))
        let policy = element("settings-privacy-policy", in: app)
        for _ in 0..<3 where !policy.exists { location.swipeUp() }
        XCTAssertTrue(policy.waitForExistence(timeout: 2), "The Privacy page links the policy")
    }

    /// The apps whose links may open (issue #120): none at first, a refused scheme says why,
    /// an added one asks before opening and can be taken off again. No link is opened.
    @MainActor
    func testAppsForLinksCanBeAddedAndRemovedOnThePrivacyPage() {
        let app = launch(resettingSettings: true)
        guard let field = openAppLinkField(in: app) else { return }
        XCTAssertFalse(element("settings-app-link-zotero", in: app).exists, "No app is allowed at first")

        field.tap()
        field.typeText("javascript\n")
        XCTAssertTrue(element("settings-app-links-problem", in: app).waitForPresence(timeout: 5))
        XCTAssertFalse(element("settings-app-link-javascript", in: app).exists)

        let refused = field.value as? String ?? ""
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: refused.count))
        field.typeText("zotero\n")
        XCTAssertTrue(element("settings-app-link-zotero", in: app).waitForPresence(timeout: 5))
        XCTAssertFalse(element("settings-app-links-problem", in: app).exists)
        let asks = app.switches["settings-app-link-ask-zotero"].firstMatch
        XCTAssertTrue(asks.waitForPresence(timeout: 5))
        XCTAssertEqual(asks.value as? String, "1", "It asks before opening until the person says otherwise")

        app.buttons["settings-app-link-remove-zotero"].firstMatch.tap()
        XCTAssertTrue(element("settings-app-link-zotero", in: app).waitForNonExistence(timeout: 5))
    }

    /// Use a made-up scheme and cancel both times. No app needs to be installed.
    @MainActor
    func testAppLinkShowsTheFullAddressAndCancelNeverRemembersTheChoice() {
        let app = launch(resettingSettings: true)
        guard let field = openAppLinkField(in: app) else { return }
        let scheme = "exampledayline"
        field.tap()
        field.typeText(scheme + "\n")
        XCTAssertTrue(element("settings-app-link-\(scheme)", in: app).waitForPresence(timeout: 5))
        app.buttons["settings-close"].firstMatch.tap()

        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()
        let notes = element("task-notes-field", in: app)
        XCTAssertTrue(notes.waitForPresence(timeout: 5))
        notes.tap()
        let address = "\(scheme)://open/items/one?source=notes&mode=read#part"
        let note = "[Read the full example document](\(address))"
        notes.typeText(note)
        guard waitForValue(note, of: notes, "The entire note was typed") else { return }
        element("task-title-field", in: app).tap()
        let formatted = element("task-notes-formatted", in: app)
        let shown = element("app-link-address", in: app)
        let remember = element("app-link-stop-asking", in: app)
        for _ in 0..<2 {
            XCTAssertTrue(formatted.waitForPresence(timeout: 5))
            formatted.tap()
            XCTAssertTrue(shown.waitForExistence(timeout: 5))
            XCTAssertEqual(shown.label, address)
            XCTAssertTrue(remember.waitForPresence(timeout: 5))
            XCTAssertEqual(remember.value as? String, "0")
            turnOn(remember, in: app)
            waitForScreen("The device choice is on before cancelling", in: app) { screen in
                screen["app-link-stop-asking"]?.value as? String == "1"
            }
            app.buttons["app-link-cancel"].firstMatch.tap()
            XCTAssertTrue(shown.waitForNonExistence(timeout: 5))
        }
    }

    @MainActor
    private func openAppLinkField(in app: XCUIApplication) -> XCUIElement? {
        openSettings(in: app)
        open(page: "privacy", in: app)
        // The form creates the scheme field only after its section scrolls into view.
        let location = element("settings-privacy-location", in: app)
        XCTAssertTrue(location.waitForExistence(timeout: 5))
        let field = app.textFields["settings-app-links-field"].firstMatch
        for _ in 0..<4 where !field.exists || !field.isHittable { app.swipeUp() }
        guard waitForStableControl(field, "The field for an app's scheme is shown", in: app) else { return nil }
        return field
    }

    @MainActor
    func testSupportIsOptionalAndCanBeDismissedWithoutBuying() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "about", in: app)
        let support = app.buttons["settings-support-dayline"].firstMatch
        let version = element("settings-app-version", in: app)
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        for _ in 0..<3 where !support.isHittable { version.swipeUp() }
        XCTAssertTrue(support.waitForPresence(timeout: 2))
        support.tap()
        let done = app.buttons["support-dayline-done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        let free = NSPredicate(format: "label CONTAINS %@", "All features stay free.")
        XCTAssertTrue(app.staticTexts.containing(free).firstMatch.exists)
        done.tap()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(support.exists)
    }

    @MainActor
    func testAboutShowsTheFullLicenceText() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "about", in: app)
        let version = element("settings-app-version", in: app)
        XCTAssertTrue(version.waitForExistence(timeout: 5))
        let licence = app.buttons["settings-licence-GRDB.swift"].firstMatch
        for _ in 0..<3 where !licence.exists { version.swipeUp() }
        XCTAssertTrue(licence.waitForPresence(timeout: 2), "About lists GRDB.swift")
        licence.tap()
        let text = element("settings-licence-text", in: app)
        XCTAssertTrue(text.waitForExistence(timeout: 5), "The row opens the notice")
        XCTAssertTrue(text.label.contains("Permission is hereby granted"), "In full")
    }

    @MainActor
    func testSyncPageOffersDiagnostics() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        open(page: "sync", in: app)
        let copy = app.buttons["settings-copy-diagnostics"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["settings-sync-now"].exists, "Sample data has nothing to sync")
        copy.tap()
        XCTAssertTrue(app.buttons["Copied"].waitForExistence(timeout: 5), "Copying says so")
    }

    // MARK: - Helpers

    @MainActor
    private func launch(resettingSettings: Bool) -> XCUIApplication {
        // The simulator's notification permission query never returns in UI tests:
        // the app answers "not asked yet" at once (UITestPermissionReminderCenter).
        .launchWithFixtures(defaults: [
            "OpenTodoResetSettings": resettingSettings ? "YES" : "NO",
            "OpenTodoStubPermissions": "YES",
        ])
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 10), "The root screen has the account button")
        account.tap()
        // With several servers the button can open a menu, whose last item is Settings.
        let close = app.buttons["settings-close"].firstMatch
        let item = app.buttons["account-settings"].firstMatch
        waitUntil("The account button opens Settings or its menu", in: app) { close.exists || item.exists }
        if item.exists { item.tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 5), "Settings opens")
    }

    @MainActor
    private func open(page: String, in app: XCUIApplication) {
        let row = app.buttons["settings-page-\(page)"].firstMatch
        XCTAssertTrue(scrollTo(row, in: app), "Settings lists \(page)")
        guard waitForStableControl(row, "Settings row \(page) is stable and tappable", in: app) else { return }
        row.tap()
    }

    /// Scrolls the Settings list until `element` exists: rows below the fold are not
    /// built until they scroll into view.
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        if element.waitForExistence(timeout: 5) { return true }
        // Swipe on a row of the sheet's own list, never on the list behind the sheet.
        let rows = ["sync", "planning", "appearance", "about"].map { app.buttons["settings-page-\($0)"].firstMatch }
        for _ in 0..<3 where !element.exists {
            guard let row = rows.first(where: { $0.exists }) else { break }
            row.swipeUp()
        }
        return element.waitForExistence(timeout: 2)
    }

    /// Turns on the switch of a `Toggle` row that is off. A plain tap flips a SwiftUI
    /// switch in this sheet; the location switch did not turn on in earlier runs of PR #176
    /// because the app waited for the system's notification permission, which the UI-test
    /// simulator never reports (now stubbed with `-OpenTodoStubPermissions`).
    @MainActor
    private func turnOn(
        _ row: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let control = row.switches.firstMatch
        guard waitForStableControl(control, "The switch settles", in: app, file: file, line: line)
        else { return }
        XCTAssertEqual(
            control.value as? String, "0", "The switch is off before it is turned on", file: file, line: line)
        control.tap()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    @MainActor
    private func wait(forSelected element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: element)
        return XCTWaiter.wait(for: [selected], timeout: timeout) == .completed
    }

    /// A day of the inline Weekend picker (design review S-3): by its identifier, or by its
    /// name where the picker's row doesn't take the identifier of its content.
    @MainActor
    private func weekendDay(_ rawValue: Int, named name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ OR label == %@", "settings-weekend-\(rawValue)", name)
        ).firstMatch
    }
}
#endif

#if os(macOS)
/// The Mac Settings window (WP-42): ⌘, opens it with toolbar tabs; the accent and the
/// Weekend day change and the Weekend day stays after a relaunch. The macOS CI job runs
/// these on the Mac's screen (`scripts/ci/mac-ui-tests.sh`, docs/workflow.md, "macOS UI
/// tests").
final class MacSettingsTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCommandCommaOpensSettingsAndChangesTheAccent() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)

        // Every tab is in the toolbar itself, none in its overflow menu.
        let tabs = [
            "Account & Server", "Sync", "Today & Upcoming", "Quick Add", "Shortcuts & Siri", "Notifications",
            "Appearance", "Privacy", "About",
        ]
        for tab in tabs {
            XCTAssertTrue(app.toolbars.buttons[tab].exists, "Settings has the \(tab) tab")
        }
        app.toolbars.buttons["Appearance"].click()
        let iris = app.buttons["settings-accent-iris"].firstMatch
        let grape = app.buttons["settings-accent-grape"].firstMatch
        XCTAssertTrue(iris.waitForExistence(timeout: 5))
        XCTAssertTrue(iris.isSelected, "Iris is the default accent")
        grape.click()
        XCTAssertTrue(wait(forSelected: grape), "Grape is chosen")
        XCTAssertFalse(iris.isSelected)
    }

    @MainActor
    func testQuickAddRecognitionSwitch() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        app.toolbars.buttons["Quick Add"].click()
        let control = app.descendants(matching: .any)["settings-quick-add-recognition"].firstMatch
        XCTAssertTrue(control.waitForExistence(timeout: 5))
        XCTAssertTrue(control.isEnabled)
        XCTAssertEqual((control.value as? NSNumber)?.intValue ?? Int(control.value as? String ?? ""), 1)
        control.click()
        XCTAssertEqual((control.value as? NSNumber)?.intValue ?? Int(control.value as? String ?? ""), 0)
    }

    @MainActor
    func testSidebarStylePersistsAcrossRelaunch() {
        func appearance(reset: Bool) -> XCUIApplication {
            let app = launch(resettingSettings: reset)
            openSettings(in: app)
            app.toolbars.buttons["Appearance"].click()
            return app
        }

        let app = appearance(reset: true)
        let original = app.buttons["settings-sidebar-clear"].firstMatch
        XCTAssertTrue(wait(forSelected: original))
        for name in ["color", "compact"] {
            let option = app.buttons["settings-sidebar-\(name)"].firstMatch
            XCTAssertTrue(option.waitForExistence(timeout: 5))
            if app.state != .runningForeground { app.activate() }
            option.click()
            XCTAssertTrue(wait(forSelected: option))
            XCTAssertFalse(original.isSelected)
        }
        app.terminate()
        let again = appearance(reset: false)
        XCTAssertTrue(wait(forSelected: again.buttons["settings-sidebar-compact"].firstMatch))
        again.buttons["settings-sidebar-clear"].firstMatch.click()
        XCTAssertTrue(wait(forSelected: again.buttons["settings-sidebar-clear"].firstMatch))
    }

    @MainActor
    func testWeekendDayPersistsAcrossRelaunch() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        if app.state != .runningForeground { app.activate() }
        app.toolbars.buttons["Today & Upcoming"].click()

        let picker = app.popUpButtons["settings-weekend"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertEqual(picker.value as? String, "Saturday", "Weekend is Saturday by default")
        picker.click()
        let sunday = app.menuItems["Sunday"].firstMatch
        guard waitUntil("Weekend menu offers Sunday", in: app, { sunday.exists && sunday.isHittable }) else { return }
        sunday.click()
        XCTAssertEqual(picker.value as? String, "Sunday")

        app.terminate()
        let relaunched = launch(resettingSettings: false)
        openSettings(in: relaunched)
        relaunched.toolbars.buttons["Today & Upcoming"].click()
        let again = relaunched.popUpButtons["settings-weekend"].firstMatch
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertEqual(again.value as? String, "Sunday", "Sunday is still the Weekend day after a relaunch")
    }

    @MainActor
    func testPrivacyPolicyLinkAndLicenceText() {
        let app = launch(resettingSettings: true)
        openSettings(in: app)
        app.toolbars.buttons["Privacy"].click()
        XCTAssertTrue(
            app.descendants(matching: .any)["settings-privacy-policy"].firstMatch.waitForExistence(timeout: 5),
            "The Privacy page links the policy")
        app.toolbars.buttons["About"].click()
        let licence = app.buttons["settings-licence-GRDB.swift"].firstMatch
        XCTAssertTrue(licence.waitForPresence(timeout: 5), "About lists GRDB.swift")
        licence.click()
        XCTAssertTrue(
            app.descendants(matching: .any)["settings-licence-text"].firstMatch.waitForExistence(timeout: 5),
            "The button opens the notice")
        let done = app.buttons["settings-licence-done"].firstMatch
        done.click()
        XCTAssertTrue(done.waitForNonExistence(timeout: 5), "Done closes it")
    }

    /// English fixture data in one fresh window (``MacLaunchArguments``: the bare
    /// `--fixtures` goes last, or the window doesn't open, issue #160).
    @MainActor
    private func launch(resettingSettings: Bool) -> XCUIApplication {
        .launchMac(defaults: ["OpenTodoResetSettings": resettingSettings ? "YES" : "NO"])
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        // The launch waited for the main window.
        app.pressKey(",", modifierFlags: .command)
        XCTAssertTrue(app.toolbars.buttons["Account & Server"].waitForExistence(timeout: 5), "⌘, opens Settings")
        moveClearOfSystemAlert(
            app.windows.containing(.button, identifier: "Account & Server").firstMatch, in: app)
    }

    @MainActor
    private func wait(forSelected element: XCUIElement, timeout: TimeInterval = 5) -> Bool {
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: element)
        return XCTWaiter.wait(for: [selected], timeout: timeout) == .completed
    }
}
#endif
