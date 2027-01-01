import XCTest

/// A project's sections and their inline Quick Add, on the English fixture project Work:
/// "No section" (7 open tasks), Meetings (3) and the empty Planning.
///
/// The steps are the same on both platforms; the classes below open Work their own way.
/// "No section" and Meetings are folded before Planning is used. That brings Planning to
/// the top of the list, so no test scrolls, and a missing row is not one the lazy list
/// has yet to build. Folding is checked by the rows it hides: the heading keeps its count.
@MainActor
private struct ProjectSections {
    static let noSection = "no-section"
    static let meetings = "fixture-en-section-meetings"
    static let planning = "fixture-en-section-planning"

    static let slides = "task-row-fixture-en-prepare-slides"
    static let standUp = "task-row-fixture-en-stand-up-notes"

    let test: XCTestCase
    let app: XCUIApplication

    var editor: XCUIElement { element("quick-add-title") }

    func element(_ identifier: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    func heading(_ section: String) -> XCUIElement { element("section-heading-\(section)") }

    func addButton(_ section: String) -> XCUIElement { element("section-add-\(section)") }

    /// The row of a task made by the test: its ID is new, so it is found by its title.
    func row(titled title: String) -> XCUIElement {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", title)
        ).firstMatch
    }

    /// Waits until the section's heading reads `expected`, its name and its open count.
    func waitForHeading(
        _ section: String, _ expected: String, file: StaticString = #filePath, line: UInt = #line
    ) {
        let heading = heading(section)
        test.waitUntil("The heading reads \"\(expected)\"", in: app, file: file, line: line) {
            // The Mac can report a control's name as its title instead of its label.
            guard let state = try? heading.snapshot() else { return false }
            return state.label == expected || state.title == expected
        }
    }

    /// Taps or clicks `element` once it can be reached and stands still: folding a section
    /// moves the rows below it, with an animation on the Mac.
    func press(_ element: XCUIElement, _ name: String, file: StaticString = #filePath, line: UInt = #line) {
        guard test.waitForStableControl(element, "\(name) can be pressed", in: app, file: file, line: line)
        else { return }
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    /// Folds or unfolds the section and waits until `content` is hidden or shown.
    func setExpanded(
        _ expanded: Bool, _ section: String, showing content: XCUIElement,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(content.exists, !expanded, "\(section) starts in the other state", file: file, line: line)
        let heading = heading(section)
        press(heading, "The heading of \(section)", file: file, line: line)
        test.waitUntil(
            "\(section) \(expanded ? "shows" : "hides") its content", in: app, file: file, line: line
        ) {
            heading.exists && content.exists == expanded
        }
        #if os(iOS)
        XCTAssertEqual(
            heading.value as? String, expanded ? "Expanded" : "Collapsed", "VoiceOver reads the state",
            file: file, line: line)
        #endif
    }

    /// Folds the two sections above Planning, which is empty and offers Add Task.
    func bringUpPlanning(file: StaticString = #filePath, line: UInt = #line) {
        test.waitUntil("Work shows its first tasks", in: app, file: file, line: line) {
            element(Self.slides).exists
        }
        setExpanded(false, Self.noSection, showing: element(Self.slides), file: file, line: line)
        test.waitUntil("Meetings shows its tasks", in: app, file: file, line: line) {
            element(Self.standUp).exists
        }
        setExpanded(false, Self.meetings, showing: element(Self.standUp), file: file, line: line)
        waitForHeading(Self.planning, "Planning, no open tasks", file: file, line: line)
        test.waitUntil("The empty Planning offers Add Task", in: app, file: file, line: line) {
            addButton(Self.planning).exists
        }
    }

    /// Opens Planning's inline editor and waits until its title has the keyboard focus.
    func openEditor(file: StaticString = #filePath, line: UInt = #line) {
        press(addButton(Self.planning), "Planning's Add Task", file: file, line: line)
        test.waitUntil("The inline editor opens with the title focused", in: app, file: file, line: line) {
            editor.exists && (editor.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        XCTAssertFalse(
            addButton(Self.planning).exists, "The editor takes the place of Planning's Add Task", file: file,
            line: line)
        #if os(iOS)
        XCTAssertEqual(
            element("quick-add-target").label, "Add to: Work › Planning", "The editor names its section", file: file,
            line: line)
        #endif
    }

    /// Waits until the editor gave way to Planning's Add Task.
    func waitForEditorToClose(file: StaticString = #filePath, line: UInt = #line) {
        test.waitUntil("The editor closes and Add Task is back", in: app, file: file, line: line) {
            !editor.exists && addButton(Self.planning).exists
        }
    }

    // MARK: - Flows

    func checkFoldingIsIndependent() {
        waitForHeading(Self.noSection, "No section, 7 open tasks")
        bringUpPlanning()
        XCTAssertGreaterThan(
            heading(Self.planning).frame.minY, heading(Self.meetings).frame.minY, "Sections keep the server's order")
        waitForHeading(Self.noSection, "No section, 7 open tasks")
        waitForHeading(Self.meetings, "Meetings, 3 open tasks")

        // Planning folds too, though only its Add Task goes.
        setExpanded(false, Self.planning, showing: addButton(Self.planning))
        setExpanded(true, Self.planning, showing: addButton(Self.planning))

        setExpanded(true, Self.meetings, showing: element(Self.standUp))
        XCTAssertFalse(element(Self.slides).exists, "No section stays folded while Meetings unfolds")
        setExpanded(true, Self.noSection, showing: element(Self.slides))
    }

    /// Saves with Return, then undoes the save with `undo`.
    func checkInlineAdd(undo: () -> Void) {
        let cleanup = test.addQuickAddDraftCleanup()
        let title = "Compare venues"
        bringUpPlanning()
        openEditor()
        app.typeText(title)
        test.waitForValue(title, of: editor)
        #if os(macOS)
        app.pressKey(.return, modifierFlags: [])
        #else
        app.typeText("\n")
        #endif

        waitForEditorToClose()
        cleanup.draftWasDiscarded()
        waitForHeading(Self.planning, "Planning, 1 open task")
        waitForHeading(Self.noSection, "No section, 7 open tasks")
        waitForHeading(Self.meetings, "Meetings, 3 open tasks")

        // The task is in Planning: folding Planning hides it, and the count stays.
        let added = row(titled: title)
        setExpanded(false, Self.planning, showing: added)
        waitForHeading(Self.planning, "Planning, 1 open task")
        setExpanded(true, Self.planning, showing: added)

        undo()
        waitForHeading(Self.planning, "Planning, no open tasks")
        test.waitUntil("Undo removes the task", in: app) { !added.exists }
    }

    /// Folding keeps the typed text; Cancel and Discard drop it and add nothing.
    func checkCancel() {
        let cleanup = test.addQuickAddDraftCleanup()
        let title = "Book the workshop room"
        bringUpPlanning()
        openEditor()
        app.typeText(title)
        test.waitForValue(title, of: editor)

        setExpanded(false, Self.planning, showing: editor)
        setExpanded(true, Self.planning, showing: addButton(Self.planning))
        openEditor()
        test.waitForValue(title, of: editor, "Folding the section keeps the draft")

        // Not `press`: the keyboard may cover Cancel, and the tap itself scrolls it into view.
        let cancel = app.buttons["quick-add-cancel"].firstMatch
        #if os(macOS)
        cancel.click()
        #else
        cancel.tap()
        #endif
        press(app.buttons["Discard"].firstMatch, "Discard")

        waitForEditorToClose()
        cleanup.draftWasDiscarded()
        waitForHeading(Self.planning, "Planning, no open tasks")
        XCTAssertFalse(row(titled: title).exists, "Nothing was added")

        openEditor()
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "The next editor starts empty")
    }
}

#if os(iOS)
/// Project sections and inline Quick Add on iPhone (``ProjectSections``).
final class ProjectSectionCaptureUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSectionsFoldIndependently() {
        openWork().checkFoldingIsIndependent()
    }

    @MainActor
    func testInlineAddLandsInPlanningAndCanBeUndone() {
        let sections = openWork()
        sections.checkInlineAdd {
            sections.press(sections.app.buttons["undo-button"].firstMatch, "Undo")
        }
    }

    @MainActor
    func testCancelledInlineAddLeavesPlanningEmpty() {
        openWork().checkCancel()
    }

    @MainActor
    private func openWork() -> ProjectSections {
        let app = XCUIApplication.launchWithFixtures()
        let sections = ProjectSections(test: self, app: app)
        let tab = app.tabBars.buttons["Projects"].firstMatch
        let button = app.buttons["Projects"].firstMatch
        waitUntil("The Projects tab shows", in: app) { tab.exists || button.exists }
        sections.press(tab.exists ? tab : button, "Projects")
        sections.press(sections.element("project-row-fixture-en-project-work"), "Work")
        return sections
    }
}
#endif

#if os(macOS)
/// Project sections and inline Quick Add on the Mac (``ProjectSections``).
final class MacProjectSectionCaptureUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testSectionsFoldIndependently() {
        openWork().checkFoldingIsIndependent()
    }

    @MainActor
    func testInlineAddLandsInPlanningAndCanBeUndone() {
        let sections = openWork()
        sections.checkInlineAdd {
            sections.app.menuBars.menuBarItems["Edit"].click()
            sections.press(sections.app.menuItems["Undo Add Task"].firstMatch, "Edit › Undo Add Task")
        }
    }

    @MainActor
    func testCancelledInlineAddLeavesPlanningEmpty() {
        openWork().checkCancel()
    }

    @MainActor
    private func openWork() -> ProjectSections {
        let sections = ProjectSections(test: self, app: .launchMac())
        sections.press(sections.element("sidebar-project:fixture-en-project-work"), "Work in the sidebar")
        return sections
    }
}
#endif
