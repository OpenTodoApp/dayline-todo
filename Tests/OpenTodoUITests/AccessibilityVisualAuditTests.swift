import XCTest

#if os(iOS)
/// The checks of the system's accessibility audit that look at how a screen is drawn:
/// contrast, the size of hit regions, and text that ignores Dynamic Type or is cut off.
/// On the same iPhone screens as ``AccessibilityAuditTests``, in the system's appearance.
/// German runs only the two text checks, because its words are longer and its colours and
/// touch targets are the same.
///
/// Screen by screen, the audits go from reported to required (F-21): Settings in both
/// languages and the English Inbox fail on any issue that isn't accepted with its reason
/// (``AcceptedAuditIssue``). The other screens still report theirs (``AuditOutcome/reported``)
/// until their findings are fixed; docs/workflow.md, "Accessibility audits".
final class AccessibilityVisualAuditTests: XCTestCase {
    private static var all: XCUIAccessibilityAuditType { [.contrast, .hitRegion, .dynamicType, .textClipped] }
    private static var text: XCUIAccessibilityAuditType { [.dynamicType, .textClipped] }

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    func testTodayAndInbox() throws {
        try auditTodayAndInbox(in: .english, for: Self.all, inbox: .required)
    }

    @MainActor
    func testTodayAndInboxInGerman() throws {
        try auditTodayAndInbox(in: .german, for: Self.text)
    }

    // A slow simulator can still be inspecting Projects when the combined test times out.
    // Give each screen its own XCTest allowance without changing the audit types.
    @MainActor
    func testUpcoming() throws {
        try auditList(.upcoming, in: .english, for: Self.all)
    }

    @MainActor
    func testUpcomingInGerman() throws {
        try auditList(.upcoming, in: .german, for: Self.text)
    }

    @MainActor
    func testProjects() throws {
        try auditList(.projects, in: .english, for: Self.all)
    }

    @MainActor
    func testProjectsInGerman() throws {
        try auditList(.projects, in: .german, for: Self.text)
    }

    @MainActor
    func testTaskDetail() throws {
        try auditTaskDetail(in: .english, for: Self.all)
    }

    @MainActor
    func testTaskDetailInGerman() throws {
        try auditTaskDetail(in: .german, for: Self.text)
    }

    @MainActor
    func testQuickAdd() throws {
        try auditQuickAdd(in: .english, for: Self.all)
    }

    @MainActor
    func testQuickAddInGerman() throws {
        try auditQuickAdd(in: .german, for: Self.text)
    }

    @MainActor
    func testSettings() throws {
        try auditSettings(in: .english, for: Self.all)
    }

    @MainActor
    func testSettingsInGerman() throws {
        try auditSettings(in: .german, for: Self.text)
    }

    // MARK: - Screens

    @MainActor
    private func auditTodayAndInbox(
        in language: AuditLanguage, for types: XCUIAccessibilityAuditType, inbox: AuditOutcome = .reported
    ) throws {
        guard let app = launchForAudit(in: language) else { return }
        try audit(app, "Today", for: types, outcome: .reported)
        guard openForAudit(.inbox, in: app, language: language) else { return }
        try audit(app, "Inbox", for: types, outcome: inbox)
    }

    @MainActor
    private func auditList(_ list: AuditList, in language: AuditLanguage, for types: XCUIAccessibilityAuditType) throws
    {
        guard let app = launchForAudit(in: language), openForAudit(list, in: app, language: language)
        else { return }
        try audit(app, list.tab(in: .english), for: types, outcome: .reported)
    }

    @MainActor
    private func auditTaskDetail(in language: AuditLanguage, for types: XCUIAccessibilityAuditType) throws {
        guard let app = launchForAudit(in: language), openTaskDetailForAudit(in: app, language: language)
        else { return }
        try audit(app, "Task detail", for: types, outcome: .reported)
    }

    @MainActor
    private func auditQuickAdd(in language: AuditLanguage, for types: XCUIAccessibilityAuditType) throws {
        let draftCleanup = addQuickAddDraftCleanup()
        guard let app = launchForAudit(in: language) else { return }
        let title = tapAddTask(in: app)
        let priority = auditElement("quick-add-priority", in: app)
        guard waitForStableControl(priority, "Quick Add controls have settled", in: app) else { return }
        // On first use, iOS can cover the keyboard with a QuickPath tutorial.
        // Dismiss only that introduction so the audit sees the usual editing state.
        let tutorial = app.staticTexts.matching(
            NSPredicate(format: "label CONTAINS[c] 'sliding your finger' OR label CONTAINS[c] 'mit dem Finger'")
        ).firstMatch
        if tutorial.exists {
            let next = app.buttons.matching(NSPredicate(format: "label IN %@", ["Continue", "Fortfahren", "Weiter"]))
                .firstMatch
            guard waitForStableControl(next, "Keyboard tutorial can be dismissed", in: app) else { return }
            next.tap()
            XCTAssertTrue(tutorial.waitForNonExistence(timeout: 5))
            guard waitForStableControl(priority, "Quick Add has its normal size", in: app) else { return }
        }
        try audit(app, "Quick Add", for: types, outcome: .reported)

        app.buttons["quick-add-cancel"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5), "An unedited draft closes at once")
        draftCleanup.draftWasDiscarded()
    }

    @MainActor
    private func auditSettings(in language: AuditLanguage, for types: XCUIAccessibilityAuditType) throws {
        guard let app = launchForAudit(in: language), openSettingsForAudit(in: app) else { return }
        try audit(app, "Settings", for: types)
    }
}

/// The accessibility audit of the regular-width layout (`WideSidebarLayout`): the sidebar
/// beside a list and beside a task's detail. CI runs it with `WideSidebarUITests` on a
/// large iPhone in landscape and on an iPad (`scripts/ci/run-apple-tests.sh`); it is
/// skipped where the layout isn't on screen. Issues are reported (``AuditOutcome/reported``).
final class WideAccessibilityAuditTests: XCTestCase {
    private static var types: XCUIAccessibilityAuditType {
        [.sufficientElementDescription, .contrast, .hitRegion, .dynamicType, .textClipped]
    }

    override func setUp() {
        continueAfterFailure = true
    }

    @MainActor
    override func tearDown() async throws {
        XCUIDevice.shared.orientation = .portrait
    }

    // Each system audit needs its own XCTest time allowance on slower simulators.
    @MainActor
    func testSidebarWithList() throws {
        try auditList(in: .english)
    }

    @MainActor
    func testSidebarWithListInGerman() throws {
        try auditList(in: .german)
    }

    @MainActor
    func testSidebarWithDetail() throws {
        try auditDetail(in: .english)
    }

    @MainActor
    func testSidebarWithDetailInGerman() throws {
        try auditDetail(in: .german)
    }

    @MainActor
    private func auditList(in language: AuditLanguage) throws {
        guard let app = try launchWithSidebar(in: language) else { return }
        try audit(app, "Sidebar and Today", for: Self.types, outcome: .reported)
    }

    @MainActor
    private func auditDetail(in language: AuditLanguage) throws {
        guard let app = try launchWithSidebar(in: language), openTaskDetailForAudit(in: app, language: language)
        else { return }
        try audit(app, "Sidebar and task detail", for: Self.types, outcome: .reported)
    }

    @MainActor
    private func launchWithSidebar(in language: AuditLanguage) throws -> XCUIApplication? {
        guard let app = launchForAudit(in: language) else { return nil }
        let sidebarRow = auditElement("wide-sidebar-today", in: app)
        try requireWideSidebar(sidebarRow)
        return app
    }
}
#endif
