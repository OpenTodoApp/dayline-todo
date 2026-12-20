import XCTest

/// What the performance tests share (issue #414; docs/workflow.md, "Performance").
///
/// Their budgets are Xcode's baselines (`OpenTodo.xcodeproj/xcshareddata/xcbaselines`): a
/// metric slower than its baseline by more than its allowance fails the test, on the Mac and
/// Simulator the baseline was recorded for; anywhere else the tests only measure. They run
/// only when asked for, with `OPENTODO_PERFORMANCE=1` in the test runner's environment
/// (`TEST_RUNNER_OPENTODO_PERFORMANCE=1` in front of `xcodebuild`): a measurement taken on
/// a busy CI runner says nothing, and each one launches the app several times.
///
/// They run on fixture data like every UI test (the `large` scenario with 2,750 tasks:
/// 250 in the Inbox and in each of ten projects), so the numbers can be compared from run
/// to run. Fixture data needs a Debug build; a Release build on a device is measured with
/// Instruments (docs/workflow.md).
enum PerformanceRun {
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["OPENTODO_PERFORMANCE"] == "1"
    }

    /// Skips the calling test unless the run asked for the performance tests.
    static func skipUnlessEnabled() throws {
        try XCTSkipUnless(
            isEnabled, "Performance tests run with OPENTODO_PERFORMANCE=1 (docs/workflow.md, \"Performance\")")
    }

    /// The `large` fixture scenario with 250 tasks per list (`FixtureScenario.largeTaskCount`).
    static let defaults: KeyValuePairs<String, String> = [
        "OpenTodoFixtureScenario": "large",
        "OpenTodoFixtureTaskCount": "2750",
    ]

    /// One of the large scenario's ten projects, with 250 tasks.
    static let projectRow = "project-row-fixture-en-large-project-1"

    /// From the app's `init()` to Today's first rows: the app's `LaunchToFirstList`
    /// signpost (App/Shared/LaunchSignpost.swift, the same subsystem and category).
    static var launchToFirstList: XCTOSSignpostMetric {
        XCTOSSignpostMetric(subsystem: "OpenTodo", category: "Performance", name: "LaunchToFirstList")
    }

    /// From asking for Quick Add until its title field has the keyboard focus: the app's
    /// `QuickAddToEditor` signpost (App/Shared/QuickAdd/QuickAddSignpost.swift).
    static var quickAddToEditor: XCTOSSignpostMetric {
        XCTOSSignpostMetric(subsystem: "OpenTodo", category: "Performance", name: "QuickAddToEditor")
    }

    static func options(iterations: Int) -> XCTMeasureOptions {
        let options = XCTMeasureOptions()
        options.iterationCount = iterations
        return options
    }

    /// The first task row on screen.
    @MainActor
    static func firstTaskRow(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "task-row-"))
            .firstMatch
    }
}

#if os(iOS)
/// iPhone: launch to the first list, scrolling in Today, the Inbox and a project with
/// 250 tasks, and opening Quick Add until text can be typed.
final class PerformanceTests: XCTestCase {
    override func setUpWithError() throws {
        try PerformanceRun.skipUnlessEnabled()
        continueAfterFailure = false
    }

    /// The launch as XCTest sees it (until the app is responsive) and the app's own
    /// interval from `init()` to Today's first rows.
    @MainActor
    func testLaunchToToday() {
        measure(
            metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true), PerformanceRun.launchToFirstList],
            options: PerformanceRun.options(iterations: 5)
        ) {
            let app = XCUIApplication.launchWithFixtures(defaults: PerformanceRun.defaults)
            XCTAssertTrue(PerformanceRun.firstTaskRow(in: app).waitForExistence(timeout: 60))
        }
    }

    @MainActor
    func testScrollToday() {
        let app = launchOnToday()
        measureScrolling(in: app)
    }

    @MainActor
    func testScrollInbox() {
        let app = launchOnToday()
        selectTab("Inbox", in: app)
        XCTAssertTrue(PerformanceRun.firstTaskRow(in: app).waitForExistence(timeout: 30))
        measureScrolling(in: app)
    }

    @MainActor
    func testScrollProject() {
        let app = launchOnToday()
        selectTab("Projects", in: app)
        let project = app.descendants(matching: .any)
            .matching(identifier: PerformanceRun.projectRow).firstMatch
        XCTAssertTrue(project.waitForExistence(timeout: 30))
        project.tap()
        XCTAssertTrue(PerformanceRun.firstTaskRow(in: app).waitForExistence(timeout: 30))
        measureScrolling(in: app)
    }

    /// From the tap on Add Task until the title field has the keyboard focus, five times:
    /// the app's `QuickAddToEditor` interval, which leaves out the time XCTest takes to
    /// find the control and to see the focus. Quick Add is opened and closed once before
    /// the measurement, because the first keyboard after a boot takes seconds that say
    /// nothing about the app.
    @MainActor
    func testOpenQuickAdd() {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launchOnToday()
        openQuickAdd(in: app)
        closeQuickAdd(in: app)

        let options = PerformanceRun.options(iterations: 5)
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [PerformanceRun.quickAddToEditor], options: options) {
            openQuickAdd(in: app)
            stopMeasuring()
            closeQuickAdd(in: app)
        }
        draftCleanup.draftWasDiscarded()
    }

    /// Taps Add Task and waits until the title field has the keyboard focus.
    @MainActor
    private func openQuickAdd(in app: XCUIApplication) {
        let title = tapAddTask(in: app)
        waitUntil("Quick Add's title is focused", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
    }

    /// Cancels the empty Quick Add, which closes without asking.
    @MainActor
    private func closeQuickAdd(in app: XCUIApplication) {
        let title = app.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        app.buttons["quick-add-cancel"].firstMatch.tap()
        waitUntil("Quick Add closes", in: app) { !title.exists }
    }

    @MainActor
    private func launchOnToday() -> XCUIApplication {
        let app = XCUIApplication.launchWithFixtures(defaults: PerformanceRun.defaults)
        XCTAssertTrue(PerformanceRun.firstTaskRow(in: app).waitForExistence(timeout: 60))
        return app
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 5) {
            tab.tap()
        } else {
            app.buttons[name].firstMatch.tap()
        }
    }

    /// One fast swipe up and the list coming to rest, five times; the swipe back down is
    /// not measured. On a device the metric reports the hitch time ratio and the number of
    /// hitches; the simulator reports durations only.
    @MainActor
    private func measureScrolling(in app: XCUIApplication) {
        let collection = app.collectionViews.firstMatch
        let list: XCUIElement = collection.exists ? collection : app
        let options = PerformanceRun.options(iterations: 5)
        options.invocationOptions = [.manuallyStop]
        measure(metrics: [XCTOSSignpostMetric.scrollingAndDecelerationMetric], options: options) {
            list.swipeUp(velocity: .fast)
            stopMeasuring()
            list.swipeDown(velocity: .fast)
        }
    }
}
#endif

#if os(macOS)
/// Mac: launch to the first list, and what the app uses while nobody touches it.
///
/// The CI run of the Mac UI tests lists this class like every Mac class and reports its
/// tests as skipped. To measure, name it: `ONLY_TESTING=OpenTodoUITests/MacPerformanceTests`
/// with `scripts/ci/mac-ui-tests.sh test` (docs/workflow.md, "Performance").
final class MacPerformanceTests: XCTestCase {
    override func setUpWithError() throws {
        try PerformanceRun.skipUnlessEnabled()
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchToToday() {
        measure(
            metrics: [XCTApplicationLaunchMetric(waitUntilResponsive: true), PerformanceRun.launchToFirstList],
            options: PerformanceRun.options(iterations: 5)
        ) {
            let app = XCUIApplication.launchMac(defaults: PerformanceRun.defaults)
            XCTAssertTrue(PerformanceRun.firstTaskRow(in: app).waitForExistence(timeout: 60))
        }
    }

    /// Opening Upcoming used to build every task's ordering controls, including those
    /// far offscreen. Return to the Inbox between measurements so the list changes each time.
    @MainActor
    func testOpenLargeUpcoming() {
        let app = XCUIApplication.launchMac(
            defaults: ["OpenTodoFixtureScenario": "large", "OpenTodoFixtureTaskCount": "1000"])
        // This scenario has no panels. Probing for one through app.pressKey would
        // traverse the entire accessibility tree before every shortcut.
        let window = app.windows.firstMatch
        let row = PerformanceRun.firstTaskRow(in: app)
        let day = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "upcoming-day-")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 60))

        let options = PerformanceRun.options(iterations: 3)
        options.invocationOptions = [.manuallyStart]
        measure(metrics: [XCTClockMetric(), XCTMemoryMetric(application: app)], options: options) {
            window.typeKey("1", modifierFlags: .command)
            XCTAssertTrue(day.waitForNonExistence(timeout: 10))
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            startMeasuring()
            window.typeKey("3", modifierFlags: .command)
            XCTAssertTrue(day.waitForExistence(timeout: 15))
            XCTAssertTrue(row.waitForExistence(timeout: 10))
        }
    }

    /// The app's processor use over 30 s with its window open and nothing happening, three
    /// times. An idle app should use next to none; a timer or an observation that keeps
    /// firing shows here as CPU time and instructions. Wake-ups themselves are not an
    /// XCTest metric: docs/workflow.md says how to count them.
    @MainActor
    func testIdleWithWindow() {
        let app = XCUIApplication.launchMac(defaults: PerformanceRun.defaults)
        XCTAssertTrue(PerformanceRun.firstTaskRow(in: app).waitForExistence(timeout: 60))
        // Let the launch settle: the lists' first snapshots, Spotlight, the counts.
        Thread.sleep(forTimeInterval: 10)
        measure(metrics: [XCTCPUMetric(application: app)], options: PerformanceRun.options(iterations: 3)) {
            Thread.sleep(forTimeInterval: 30)
        }
    }
}
#endif
