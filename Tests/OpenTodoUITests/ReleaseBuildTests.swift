import XCTest

#if !DEBUG
#if os(iOS)
/// The iPhone app as a Release build runs it (WP-16): the fixture data, the fake sign-in and
/// every UI-test launch argument are compiled out of Release builds (audit I-14), so this
/// class exists only in a Release build of the UI tests. The full CI matrix builds it with
/// the app in Release and runs it on a fresh simulator (`scripts/ci/run-apple-tests.sh`,
/// group `release`; docs/workflow.md, "CI").
///
/// `scripts/release/verify_archive.py` checks that the test hooks' text is not in an
/// archive; this checks what a Release build does with them: nothing. A first launch with
/// the UI tests' arguments is the first launch of a new install, and the demo data that App
/// Review sees opens Today, Quick Add and Settings.
final class ReleaseBuildTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFirstLaunchIgnoresTestArgumentsAndOpensTheDemo() throws {
        // `--fixtures` and the navigation reset come with every launch; the onboarding and
        // quick action arguments would each change the screen in a Debug build.
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["OpenTodoResetOnboarding": "YES", "OpenTodoQuickAction": "upcoming"],
            flags: ["--onboarding"])

        let next = app.buttons["onboarding.continue"].firstMatch
        XCTAssertTrue(
            waitUntil("A new install starts on the welcome page", in: app, timeout: 30) { next.exists })
        XCTAssertFalse(
            app.descendants(matching: .any)["task-row-fixture-en-call-plumber"].firstMatch.exists,
            "No fixture data behind the welcome page")
        next.tap()

        let demo = app.buttons["onboarding.tryDemo"].firstMatch
        XCTAssertTrue(waitUntil("The Connect page offers the demo data", in: app) { demo.exists })
        demo.tap()
        let start = app.buttons["onboarding.startDemo"].firstMatch
        XCTAssertTrue(waitUntil("The demo data's page", in: app) { start.exists })
        start.tap()

        let demoRow = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "task-row-demo-en-")).firstMatch
        XCTAssertTrue(waitUntil("Get Started opens Today with the demo data", in: app) { demoRow.exists })
        try audit(app, "Release: Today with the demo data", for: .sufficientElementDescription)

        let title = tapAddTask(in: app)
        XCTAssertTrue(title.exists, "Quick Add opens")
        XCTAssertTrue(app.buttons["quick-add-ramble"].exists, "Ramble is in Release builds too (issue #11)")
        app.buttons["quick-add-cancel"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "An unedited draft closes at once")

        XCTAssertTrue(openSettingsForAudit(in: app), "Settings opens from the account button")
        app.buttons["settings-close"].firstMatch.tap()
        XCTAssertTrue(waitUntil("Settings closes", in: app) { demoRow.exists })
    }
}
#endif
#endif
