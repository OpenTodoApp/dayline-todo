import XCTest

/// Opening Work via the overview must reach the same project and sections as the sidebar.
@MainActor
func checkProjectOverview(_ app: XCUIApplication) {
    func element(_ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }
    let work = element("project-overview-row-fixture-en-project-work")
    XCTAssertTrue(element("project-overview-archived").waitForPresence(timeout: 10))
    XCTAssertTrue(work.wait(for: \.isHittable, toEqual: true, timeout: 10))
    #if os(macOS)
    work.click()
    #else
    work.tap()
    #endif
    XCTAssertTrue(element("section-heading-no-section").waitForPresence(timeout: 10))
}

@MainActor
private func pressOverviewItem(_ id: String, in app: XCUIApplication) {
    let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
    guard item.wait(for: \.isHittable, toEqual: true, timeout: 10) else {
        return XCTFail("Could not reach \(id)")
    }
    #if os(macOS)
    item.click()
    #else
    item.tap()
    #endif
}

@MainActor
func showArchivedProjects(_ archived: Bool, in app: XCUIApplication) {
    #if os(iOS)
    // The accessible switch spans the row. Its centre is the label, outside the thumb.
    let toggle = app.switches["project-overview-archived"].firstMatch
    XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 10))
    toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
    let changed = NSPredicate(format: "value == %@", archived ? "1" : "0")
    let state = XCTNSPredicateExpectation(predicate: changed, object: toggle)
    XCTAssertEqual(XCTWaiter.wait(for: [state], timeout: 5), .completed)
    #else
    pressOverviewItem("project-overview-archived", in: app)
    #endif
}

@MainActor
private func checkArchive(_ app: XCUIApplication) {
    let menu = "project-overview-menu-fixture-en-project-work"
    let row = app.descendants(matching: .any)["project-overview-row-fixture-en-project-work"].firstMatch
    pressOverviewItem(menu, in: app)
    pressOverviewItem("structure-archive-project", in: app)
    pressOverviewItem("structure-archive-confirm", in: app)
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    showArchivedProjects(true, in: app)
    pressOverviewItem(menu, in: app)
    pressOverviewItem("structure-restore-project", in: app)
    XCTAssertTrue(row.waitForNonExistence(timeout: 10))
    showArchivedProjects(false, in: app)
    checkProjectOverview(app)
    let task = app.descendants(matching: .any)["task-row-fixture-en-prepare-slides"].firstMatch
    XCTAssertTrue(task.waitForPresence(timeout: 10))
}

@MainActor
private func checkFilters(_ app: XCUIApplication) {
    pressOverviewItem("filters-filter-due-today", in: app)
    pressOverviewItem("filters-back", in: app)
    let overdue = app.descendants(matching: .any)["filters-filter-overdue"].firstMatch
    XCTAssertTrue(overdue.waitForPresence(timeout: 10))
}

#if os(iOS)
final class ProjectOverviewUITests: XCTestCase {
    @MainActor
    private func open(_ id: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication.launchWithFixtures()
        let tab = app.tabBars.buttons["Projects"].firstMatch
        let button = app.buttons["Projects"].firstMatch
        waitUntil("Projects is reachable", in: app) { tab.exists || button.exists }
        (tab.exists ? tab : button).tap()
        pressOverviewItem(id, in: app)
        return app
    }

    @MainActor
    func testOpenWorkFromOverview() {
        checkProjectOverview(open("projects-open-overview"))
    }

    @MainActor
    func testArchiveAndRestoreWork() {
        checkArchive(open("projects-open-overview"))
    }

    @MainActor
    func testFiltersAndBack() {
        checkFilters(open("projects-filters"))
    }

    @MainActor
    func testReportingOpensWithFilters() {
        let app = open("projects-reporting")
        for id in ["reporting-filter-period", "reporting-filter-project", "reporting-filter-type"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForPresence(timeout: 10), id)
        }
    }
}
#endif

#if os(macOS)
final class MacProjectOverviewUITests: XCTestCase {
    @MainActor
    private func open(_ id: String) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication.launchMac()
        moveClearOfSystemAlert(app.windows.firstMatch, in: app)
        pressOverviewItem(id, in: app)
        return app
    }

    @MainActor
    func testOpenWorkFromOverview() {
        checkProjectOverview(open("sidebar-projects"))
    }

    @MainActor
    func testArchiveAndRestoreWork() {
        checkArchive(open("sidebar-projects"))
    }

    @MainActor
    func testFiltersAndBack() {
        checkFilters(open("sidebar-filters"))
    }

    @MainActor
    func testReportingOpensWithFilters() {
        let app = open("sidebar-reporting")
        for id in ["reporting-filter-period", "reporting-filter-project", "reporting-filter-type"] {
            XCTAssertTrue(app.descendants(matching: .any)[id].firstMatch.waitForPresence(timeout: 10), id)
        }
    }
}
#endif
