import XCTest

#if os(iOS)
/// A project's row says how far the project is, in every layout and style of the sidebar: its
/// progress as the row's value and its open tasks, for a project, a sub-project and an archived
/// project. What the ring looks like is in the screen snapshots (`regularWidthProjectProgress`).
private struct ProjectProgress {
    let id: String
    let name: String
    /// Tasks still open; the sidebar shows no count for none.
    let open: Int
    /// The row's value for VoiceOver.
    let value: String

    static let home = ProjectProgress(id: "fixture-en-project-home", name: "Home", open: 6, value: "25% complete")
    /// Home's sub-project.
    static let nested = ProjectProgress(
        id: "fixture-en-project-long-name", name: "Renovation of the old farmhouse", open: 0, value: "0% complete")
    static let work = ProjectProgress(id: "fixture-en-project-work", name: "Work", open: 10, value: "17% complete")
    static let all = [home, nested, work]
}

/// In the Projects tab of the tab bar's layout.
final class ProjectProgressUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testProjectsTab() throws {
        try checkProjectsTab(size: "UICTContentSizeCategoryL")
    }

    @MainActor
    func testProjectsTabAtTheLargestTextSize() throws {
        try checkProjectsTab(size: "UICTContentSizeCategoryAccessibilityXXXL")
    }

    @MainActor
    private func checkProjectsTab(size: String) throws {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["UIPreferredContentSizeCategoryName": size, "appearance.sidebarStyle": "compact"])
        let tab = app.tabBars.buttons["Projects"].firstMatch
        guard tab.waitForPresence(timeout: 12) else { throw XCTSkip("The sidebar's layout is on screen") }
        tab.tap()
        for project in ProjectProgress.all {
            let row = app.descendants(matching: .any)["project-row-\(project.id)"].firstMatch
            scrollClearOfBottomBars(row, in: app)
            XCTAssertEqual(row.value as? String, project.value, project.name)
            let tasks = project.open == 0 ? "no open tasks" : "\(project.open) open tasks"
            XCTAssertTrue(row.label.hasPrefix(project.name) && row.label.hasSuffix(tasks), row.label)
        }
        keepScreenshot(of: app, "Projects tab \(size)")
    }
}

/// In the sidebar. Part of `WideSidebarUITests`, because CI runs that class on the iPads.
extension WideSidebarUITests {
    // The icon style changes the lists' icons, never the projects' rings.

    @MainActor
    func testProjectProgressWithClearIcons() throws {
        try checkProgress(style: "clear")
    }

    @MainActor
    func testProjectProgressWithColorIcons() throws {
        try checkProgress(style: "color")
    }

    @MainActor
    func testProjectProgressWithCompactIcons() throws {
        try checkProgress(style: "compact")
    }

    /// The sidebar beside a list in portrait, its narrowest.
    @MainActor
    func testProjectProgressInPortrait() throws {
        let app = XCUIApplication.launchWithFixtures(defaults: ["appearance.sidebarStyle": "compact"])
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("An iPhone has tabs in portrait") }
        XCUIDevice.shared.orientation = .portrait
        guard app.descendants(matching: .any)["wide-sidebar-today"].firstMatch.waitForPresence(timeout: 8) else {
            throw XCTSkip("The sidebar is hidden in portrait")
        }
        checkProgress("portrait", in: app)
    }

    /// At the largest text size the ring and the count have a line of their own above the name.
    @MainActor
    func testProjectProgressAtTheLargestTextSize() throws {
        let app = XCUIApplication.launchWithFixtures(
            defaults: [
                "UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL",
                "appearance.sidebarStyle": "compact",
            ])
        try requireWideSidebar(app.descendants(matching: .any)["wide-sidebar-inbox"].firstMatch)
        let footer = app.descendants(matching: .any)["sidebar-help"].firstMatch
        for project in ProjectProgress.all {
            let row = sidebarRow(of: project, in: app)
            for _ in 0..<12 {
                if row.exists, row.isHittable, row.frame.maxY <= footer.frame.minY { break }
                app.collectionViews["Sidebar"].firstMatch.swipeUp(velocity: .slow)
            }
            waitUntil("The sidebar lists \(project.name)", in: app) { row.exists }
            check(row, project)
            keepScreenshot(of: app, "Sidebar at AX5, \(project.name)")
        }
    }

    @MainActor
    private func checkProgress(style: String) throws {
        let app = XCUIApplication.launchWithFixtures(defaults: ["appearance.sidebarStyle": style])
        try requireWideSidebar(app.descendants(matching: .any)["wide-sidebar-today"].firstMatch)
        checkProgress(style, in: app)
    }

    @MainActor
    private func checkProgress(_ style: String, in app: XCUIApplication) {
        for project in ProjectProgress.all {
            let row = sidebarRow(of: project, in: app)
            waitUntil("The sidebar lists \(project.name)", in: app) { row.exists }
            check(row, project)
        }
        keepScreenshot(of: app, "Sidebar \(style)")

        // Archived, the project keeps its row and its progress under Archived.
        let row = sidebarRow(of: .work, in: app)
        row.tap()
        for (button, action) in [
            ("project-more-menu", "Work's menu can be opened"), ("structure-archive-project", "Work can be archived"),
            ("structure-archive-confirm", "Archiving asks first"),
        ] {
            let control = app.descendants(matching: .any)[button].firstMatch
            guard waitForStableControl(control, action, in: app) else { return }
            control.tap()
        }
        // Its group opens, because the list shows the project.
        let archived = app.descendants(matching: .any)["wide-group-archived"].firstMatch
        waitUntil("Work is listed under Archived", in: app) {
            archived.exists && row.exists && row.frame.minY > archived.frame.minY
        }
        check(row, .work)
        keepScreenshot(of: app, "Sidebar \(style), Work archived")
    }

    @MainActor
    private func sidebarRow(of project: ProjectProgress, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["wide-sidebar-project-\(project.id)"].firstMatch
    }

    /// The progress as the value, the open tasks beside the name.
    @MainActor
    private func check(_ row: XCUIElement, _ project: ProjectProgress) {
        XCTAssertEqual(row.value as? String, project.value, project.name)
        XCTAssertTrue(row.label.hasPrefix(project.name), row.label)
        if project.open > 0 { XCTAssertTrue(row.label.hasSuffix(", \(project.open)"), row.label) }
    }
}

extension XCTestCase {
    @MainActor
    fileprivate func keepScreenshot(of app: XCUIApplication, _ name: String) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
#endif
