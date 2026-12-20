import XCTest

#if os(iOS)
/// The first-run onboarding (issue #193) on the English fixture data. UI tests never see
/// it unless they ask: `--onboarding` applies the real once-per-install rule, and
/// `-OpenTodoResetOnboarding YES` makes the launch a first run.
final class OnboardingTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    /// Welcome → Connect → Try the Demo Data → Get Started lands on Today; the next launch
    /// opens on Today without the onboarding.
    @MainActor
    func testFirstRunThroughTheDemoDataToTodayAndNotAgain() {
        let app = launch(firstRun: true)
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForExistence(timeout: 10), "The first launch shows the welcome page")
        XCTAssertTrue(app.staticTexts["Welcome to Dayline"].exists)
        XCTAssertFalse(app.tabBars.firstMatch.exists, "No list behind the onboarding")
        XCTAssertTrue(
            app.descendants(matching: .any)["onboarding.privacyPolicy"].firstMatch.exists,
            "The welcome page links the privacy policy")
        next.tap()

        let demo = app.buttons["onboarding.tryDemo"]
        XCTAssertTrue(demo.waitForExistence(timeout: 5), "The Connect page")
        XCTAssertTrue(app.buttons["onboarding.connectServer"].exists, "Connect a Server is offered too")
        demo.tap()

        let start = app.buttons["onboarding.startDemo"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "The demo data's page")
        XCTAssertTrue(app.staticTexts["The Demo Data Is Ready"].exists)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "when Dayline quits"))
            .firstMatch.exists)
        start.tap()

        XCTAssertTrue(todayRow(in: app).waitForExistence(timeout: 10), "Get Started opens Today")
        XCTAssertFalse(app.buttons["onboarding.continue"].exists)

        app.terminate()
        let second = launch(firstRun: false)
        XCTAssertTrue(todayRow(in: second).waitForExistence(timeout: 10), "The second launch opens on Today")
        XCTAssertFalse(second.buttons["onboarding.continue"].exists, "The onboarding is shown once")
    }

    /// Connect a Server hands over to the sign-in flow; its Cancel comes back to the
    /// Connect page.
    @MainActor
    func testConnectHandsOverToTheSignInFlowAndCancelComesBack() {
        let app = XCUIApplication.signIn(
            scenario: "tunnelOnly", defaults: ["OpenTodoResetOnboarding": "YES"], flags: ["--onboarding"])
        let next = app.buttons["onboarding.continue"]
        XCTAssertTrue(next.waitForPresence(timeout: 10), "The onboarding comes before the sign-in flow")
        next.tap()
        let connect = app.buttons["onboarding.connectServer"]
        XCTAssertTrue(connect.waitForPresence(timeout: 5))
        connect.tap()

        XCTAssertTrue(app.textFields["signIn.server"].waitForExistence(timeout: 5), "The existing sign-in flow")
        let cancel = app.buttons["signIn.cancel"]
        XCTAssertTrue(cancel.exists, "The sign-in flow can go back to the onboarding")
        cancel.tap()
        XCTAssertTrue(app.buttons["onboarding.connectServer"].waitForExistence(timeout: 5), "Back on the Connect page")

        // Signing in finishes the onboarding.
        app.buttons["onboarding.connectServer"].tap()
        app.enterServer()
        app.enterAPIToken()
        app.expectSignedIn(connection: "Connected directly")
        app.buttons["signIn.start"].tap()
        XCTAssertTrue(app.staticTexts["Today"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["onboarding.continue"].exists)
    }

    /// Settings › About › Show Welcome shows the welcome page again; signed in, its button
    /// is Done and goes back to the lists.
    @MainActor
    func testShowWelcomeFromSettings() {
        let app = launch(firstRun: false, asksForOnboarding: false)
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 10))
        account.tap()
        let about = app.buttons["settings-page-about"].firstMatch
        for _ in 0..<3 where !about.exists {
            app.buttons["settings-page-sync"].firstMatch.swipeUp()
        }
        XCTAssertTrue(about.waitForPresence(timeout: 5), "Settings lists About")
        about.tap()
        let showWelcome = app.buttons["settings-show-welcome"].firstMatch
        XCTAssertTrue(showWelcome.waitForPresence(timeout: 5), "About has Show Welcome")
        showWelcome.tap()

        let done = app.buttons["onboarding.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "The welcome page, with Done while signed in")
        XCTAssertTrue(app.staticTexts["Welcome to Dayline"].exists)
        XCTAssertFalse(app.buttons["onboarding.continue"].exists)
        done.tap()
        XCTAssertTrue(todayRow(in: app).waitForExistence(timeout: 10), "Done goes back to the lists")
    }

    /// After a sign-out the sign-in flow links the privacy policy and offers the demo data, as
    /// the first run does (audit I-6): Try the Demo Data shows the demo data's page, and Get
    /// Started opens Today.
    @MainActor
    func testSignInAfterSignOutOffersThePrivacyPolicyAndTheDemoData() {
        let app = launch(firstRun: false, asksForOnboarding: false)
        let account = app.buttons["account-button"].firstMatch
        XCTAssertTrue(account.waitForPresence(timeout: 10), "Today has the account button")
        account.tap()
        let accountPage = app.buttons["settings-page-account"].firstMatch
        XCTAssertTrue(accountPage.waitForPresence(timeout: 5))
        accountPage.tap()
        let signOut = app.buttons["settings-sign-out"].firstMatch
        XCTAssertTrue(signOut.waitForPresence(timeout: 5))
        signOut.tap()
        let confirm = app.buttons["signOut.confirm"].firstMatch
        XCTAssertTrue(confirm.waitForPresence(timeout: 5), "Signing out asks first")
        confirm.tap()

        XCTAssertTrue(app.textFields["signIn.server"].waitForExistence(timeout: 10), "The sign-in flow follows")
        XCTAssertFalse(app.buttons["signIn.cancel"].exists, "Nothing to go back to")
        let privacy = app.descendants(matching: .any)["signIn.privacyPolicy"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 5), "The sign-in flow links the privacy policy")
        XCTAssertTrue(app.staticTexts["Sample tasks on this device only. Nothing is sent anywhere."].exists)
        let demo = app.buttons["signIn.tryDemo"]
        XCTAssertTrue(demo.exists, "The sign-in flow offers the demo data")
        if !demo.isHittable { app.swipeUp() }
        demo.tap()

        let start = app.buttons["onboarding.startDemo"]
        XCTAssertTrue(start.waitForExistence(timeout: 5), "The demo data's page")
        XCTAssertTrue(app.staticTexts["The Demo Data Is Ready"].exists)
        start.tap()
        XCTAssertTrue(todayRow(in: app).waitForExistence(timeout: 10), "Get Started opens Today")
    }

    @MainActor
    func testGermanDemoExplainsTemporaryChangesBeforeCapture() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["AppleLanguages": "(de)", "AppleLocale": "de_DE", "OpenTodoResetOnboarding": "YES"],
            flags: ["--onboarding"])
        for id in ["onboarding.continue", "onboarding.tryDemo"] {
            let button = app.buttons[id].firstMatch
            XCTAssertTrue(button.waitForPresence(timeout: 10))
            button.tap()
        }
        let start = app.buttons["onboarding.startDemo"].firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "wenn Dayline beendet wird"))
            .firstMatch.exists)
        start.tap()
        XCTAssertTrue(tapAddTask(in: app).exists)
    }

    /// At AX5 the demo action is in the scroll view. The primary action stays in the bar.
    @MainActor
    func testGermanDemoIsReachableAboveTheServerButtonAtLargestTextSize() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: [
                "AppleLanguages": "(de)", "AppleLocale": "de_DE", "OpenTodoResetOnboarding": "YES",
                "UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL",
            ],
            flags: ["--onboarding"])
        let next = app.buttons["onboarding.continue"]
        guard waitForStableControl(next, "Continue settles", in: app) else { return }
        next.tap()

        let server = app.buttons["onboarding.connectServer"]
        let demo = app.buttons["onboarding.tryDemo"]
        guard waitForStableControl(server, "The server button settles after Continue", in: app) else { return }
        for _ in 0..<4 {
            if demo.exists && demo.isHittable && demo.frame.maxY <= server.frame.minY { break }
            app.swipeUp()
        }
        guard waitForStableControl(demo, "The demo action settles after scrolling", in: app) else { return }
        XCTAssertTrue(server.isHittable)
        XCTAssertGreaterThanOrEqual(demo.frame.height, 44)
        XCTAssertLessThanOrEqual(demo.frame.maxY, server.frame.minY)
        demo.tap()
        waitUntil("The demo opens", in: app) { app.buttons["onboarding.startDemo"].exists }
    }

    // MARK: - Helpers

    @MainActor
    private func launch(firstRun: Bool, asksForOnboarding: Bool = true) -> XCUIApplication {
        XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoResetOnboarding": firstRun ? "YES" : "NO"],
            flags: asksForOnboarding ? ["--onboarding"] : [])
    }

    /// A task of the English fixtures that Today lists.
    @MainActor
    private func todayRow(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "task-row-fixture-en-renew-passport").firstMatch
    }
}
#endif
