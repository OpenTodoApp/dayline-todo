import XCTest

#if os(iOS)
/// The iPhone Projects tab on the English fixture data (WP-29): projects with their
/// counts and sub-projects, a project's section headings ("No section" first, each with
/// its count), and a label's tasks. VoiceOver reads each dot row as name and count,
/// never the colour alone.
final class ProjectsTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testProjectsListReadsNamesAndCounts() {
        let app = launch()
        selectTab("Projects", in: app)

        // The dot is hidden from VoiceOver: each row reads its name and open count only.
        let home = element("project-row-fixture-en-project-home", in: app)
        XCTAssertTrue(home.waitForExistence(timeout: 10))
        XCTAssertEqual(home.label, "Home, 6 open tasks", "Own open tasks; the deferred one is counted (#152)")
        XCTAssertEqual(element("project-row-fixture-en-project-work", in: app).label, "Work, 10 open tasks")
        XCTAssertEqual(element("project-row-fixture-en-project-garden", in: app).label, "Garden, no open tasks")

        // Home's sub-project sits under it, shown by default (its disclosure triangle is open).
        let nested = element("project-row-fixture-en-project-long-name", in: app)
        XCTAssertTrue(nested.waitForExistence(timeout: 5), "Sub-projects are shown under their parent")
        XCTAssertTrue(nested.label.hasSuffix(", no open tasks"))
        XCTAssertGreaterThan(nested.frame.minY, home.frame.minY)

        // Labels below the projects, with the number of open tasks carrying them.
        let errands = element("label-row-fixture-en-label-errands", in: app)
        scrollTo(errands, in: app)
        XCTAssertEqual(errands.label, "Errands, 1 open task")
        XCTAssertGreaterThan(errands.frame.minY, home.frame.minY)
    }

    @MainActor
    func testProjectShowsSectionsWithCounts() {
        let app = launch()
        selectTab("Projects", in: app)
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()

        // "No section" first, then the sections in server order, each with its count.
        let noSection = element("section-heading-no-section", in: app)
        XCTAssertTrue(noSection.waitForExistence(timeout: 5))
        XCTAssertEqual(noSection.label, "No section, 7 open tasks")
        let meetings = element("section-heading-fixture-en-section-meetings", in: app)
        scrollTo(meetings, in: app)
        XCTAssertEqual(meetings.label, "Meetings, 3 open tasks")
        XCTAssertGreaterThan(meetings.frame.minY, noSection.frame.minY)
        XCTAssertTrue(element("task-row-fixture-en-stand-up-notes", in: app).exists)

        let planning = element("section-heading-fixture-en-section-planning", in: app)
        scrollTo(planning, in: app)
        XCTAssertEqual(planning.label, "Planning, no open tasks", "An empty section keeps its heading")
        XCTAssertGreaterThan(planning.frame.minY, meetings.frame.minY)
    }

    @MainActor
    func testProjectMenuSortsByPriority() {
        let app = launch()
        selectTab("Projects", in: app)
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()

        // Manual order: "Prepare slides" (P4) comes before "Team offsite" (P1).
        let slides = element("task-row-fixture-en-prepare-slides", in: app)
        let offsite = element("task-row-fixture-en-team-offsite", in: app)
        XCTAssertTrue(slides.waitForExistence(timeout: 5))
        XCTAssertTrue(offsite.waitForExistence(timeout: 5))
        XCTAssertLessThan(slides.frame.minY, offsite.frame.minY)

        // "…" › Sort by › Priority puts the P1 task first, inside the same heading.
        let more = app.buttons["project-more-menu"].firstMatch
        XCTAssertTrue(more.waitForPresence(timeout: 5))
        more.tap()
        let sortBy = labelled("Sort by", in: app)
        XCTAssertTrue(sortBy.waitForPresence(timeout: 5))
        sortBy.tap()
        let priority = labelled("Priority", in: app)
        XCTAssertTrue(priority.waitForPresence(timeout: 5))
        priority.tap()
        XCTAssertTrue(priority.waitForNonExistence(timeout: 5), "The menu closes")
        XCTAssertTrue(slides.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(slides.frame.minY, offsite.frame.minY)
    }

    @MainActor
    func testLabelShowsItsTasks() {
        let app = launch()
        selectTab("Projects", in: app)
        let errands = element("label-row-fixture-en-label-errands", in: app)
        XCTAssertTrue(element("project-row-fixture-en-project-home", in: app).waitForExistence(timeout: 10))
        scrollTo(errands, in: app)
        errands.tap()

        let title = element("label-screen-title", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "The label's screen opens")
        let milk = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(milk.waitForExistence(timeout: 5), "It lists the open tasks with the label")

        // A task opens its detail, and Back leads to the label again.
        milk.tap()
        let field = element("task-title-field", in: app)
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertEqual(field.value as? String, "Buy milk")
        goBack(in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Back leads to the label")
        XCTAssertTrue(milk.exists)

        goBack(in: app)
        XCTAssertTrue(errands.waitForExistence(timeout: 5), "Back leads to Projects")
    }

    /// Issue #393: deleting a project from its own screen leads back to Projects, with Undo
    /// on offer and no "deleted on another device"; restoring it from the Trash withdraws
    /// that Undo.
    @MainActor
    func testDeleteProjectFromItsScreenThenRestoreFromTrash() {
        let app = launch()
        selectTab("Projects", in: app)
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()

        let more = app.buttons["project-more-menu"].firstMatch
        XCTAssertTrue(more.waitForPresence(timeout: 5))
        more.tap()
        let delete = element("project-delete", in: app)
        XCTAssertTrue(delete.waitForPresence(timeout: 5), "The menu offers Delete…")
        delete.tap()
        let confirm = element("structure-delete-confirm", in: app)
        XCTAssertTrue(confirm.waitForPresence(timeout: 5), "Deleting asks first")
        confirm.tap()

        let undo = app.buttons["undo-button"].firstMatch
        let trash = element("projects-open-trash", in: app)
        checkTransientUI(undo, "Deleting the project offers Undo") {
            XCTAssertTrue(trash.waitForExistence(timeout: 5), "The app is back on Projects")
            XCTAssertFalse(labelled("Project not available", in: app).exists, "No guess about another device")
            XCTAssertTrue(work.waitForNonExistence(timeout: 5), "The project left the list")
        }

        scrollTo(trash, in: app)
        trash.tap()
        let actions = element("trash-actions-project-fixture-en-project-work", in: app)
        XCTAssertTrue(actions.waitForPresence(timeout: 5), "The project is in the Trash")
        actions.tap()
        let restore = app.buttons["Restore"].firstMatch
        XCTAssertTrue(restore.waitForPresence(timeout: 5))
        restore.tap()
        XCTAssertTrue(actions.waitForNonExistence(timeout: 5), "Restored: it left the Trash")
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5), "The deletion's Undo is withdrawn")
    }

    // MARK: - Helpers

    /// English fixture data on Today with empty paths, whatever an earlier run left behind.
    @MainActor
    private func launch() -> XCUIApplication {
        .launchWithFixtures()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// A menu item or button with exactly this label.
    @MainActor
    private func labelled(_ label: String, in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons[label].firstMatch
        if button.waitForExistence(timeout: 2) { return button }
        return app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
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

    /// Scrolls the list up until `element` is on screen (lists build rows lazily).
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, attempts: Int = 6) {
        for _ in 0..<attempts {
            if element.waitForExistence(timeout: 1), element.isHittable { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists, "\(element) is on screen")
    }
}
#endif
