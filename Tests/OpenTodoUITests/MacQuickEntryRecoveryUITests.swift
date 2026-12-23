#if os(macOS)
import XCTest

/// The Mac's Quick Entry panel when the app ends after a new task was stored and before the app
/// knew (issue #59), in English. The task is on disk, and so is its draft: the next launch must
/// neither lose what the user typed nor add the task twice.
///
/// The app runs on `QuickAddRecoveryFixture`: the account's own repository on a database that
/// outlives the launch, without a server. `terminate()` kills the app, so nothing is written on
/// the way out. QuickEntryRecoveryTests cover the panel below the screen, and count the unsent
/// changes; QuickAddRecoveryUITests are the same on iPhone.
final class MacQuickEntryRecoveryUITests: XCTestCase {
    /// `QuickAddRecoveryFixture.storedNotification`, which this target can't import.
    private static let storedNotification = "dayline.fixture.quick-add-stored"
    /// The fixture's only project.
    private static let project = (row: "sidebar-project:errands", name: "Errands")

    /// What the app finds on disk.
    private enum Store: String {
        /// No tasks and one project. A new task is stored, but its save is never confirmed.
        case interrupt
        /// What the last launch left.
        case reopen
    }

    override func setUp() {
        continueAfterFailure = false
    }

    /// The stored draft is the stored task: it is dropped, and the next task is one of its own.
    @MainActor
    func testInterruptedSaveIsNotOfferedAgain() {
        let draftCleanup = addQuickAddDraftCleanup()
        let interrupted = "Return the library books"
        let next = "Collect the parcel"
        let app = launch(.interrupt)
        holdSave(of: interrupted, in: app)
        end(app)

        let relaunched = launch(.reopen)
        showInbox([interrupted], in: relaunched)
        // Not under the interrupted task's IDs, which would change that task or add nothing.
        saveFromEmptyForm(next, in: relaunched)
        showInbox([interrupted, next], in: relaunched)
        draftCleanup.draftWasDiscarded()
    }

    /// The title is shortened while the save is unanswered. That is not what was stored, so it
    /// comes back, can be edited further, and is saved once, next to the stored task.
    @MainActor
    func testTitleShortenedDuringInterruptedSaveIsSavedOnceOnItsOwn() {
        let draftCleanup = addQuickAddDraftCleanup()
        let stored = "Call the plumber about the leak"
        let edited = "Call the plumber back"
        let app = launch(.interrupt)
        shorten(holdSave(of: stored, in: app), in: app)
        end(app)

        let relaunched = launch(.reopen)
        showInbox([stored], in: relaunched)
        let restored = openQuickEntry(in: relaunched)
        waitForValue("Call the plumber", of: restored, "The edit is restored")
        relaunched.pressKey(.rightArrow, modifierFlags: .command)
        relaunched.typeText(" back")
        waitForValue(edited, of: restored)
        relaunched.pressKey(.return, modifierFlags: [])
        waitUntilPanelCloses(in: relaunched)
        showInbox([stored, edited], in: relaunched)
        end(relaunched)

        // This save was confirmed: nothing is offered or added again.
        let last = launch(.reopen)
        showInbox([stored, edited], in: last)
        checkFormIsEmpty(in: last)
        draftCleanup.draftWasDiscarded()
    }

    /// A shortened title that goes to another project after the restart.
    @MainActor
    func testShortenedTitleGoesToAnotherProjectAfterRestart() {
        let draftCleanup = addQuickAddDraftCleanup()
        let stored = "Call the plumber about the leak"
        let shortened = "Call the plumber"
        let app = launch(.interrupt)
        shorten(holdSave(of: stored, in: app), in: app)
        end(app)

        let relaunched = launch(.reopen)
        let inbox = showInbox([stored], in: relaunched)
        waitForValue(shortened, of: openQuickEntry(in: relaunched), "The edit is restored")
        chooseProject(in: relaunched)
        clickAdd(in: relaunched)
        showProject([shortened], apartFrom: inbox, in: relaunched)
        showInbox([stored], in: relaunched)
        checkFormIsEmpty(in: relaunched)
        draftCleanup.draftWasDiscarded()
    }

    /// Another project is chosen while the save is unanswered. The stored task stays in the
    /// Inbox; the choice is restored and saved as a task of its own.
    @MainActor
    func testProjectChosenDuringInterruptedSaveIsRestored() {
        let draftCleanup = addQuickAddDraftCleanup()
        let name = "Buy stamps"
        let app = launch(.interrupt)
        holdSave(of: name, in: app)
        chooseProject(in: app)
        end(app)

        let relaunched = launch(.reopen)
        let inbox = showInbox([name], in: relaunched)
        waitForValue(name, of: openQuickEntry(in: relaunched), "The title is restored")
        waitForProjectAsTarget(in: relaunched)
        clickAdd(in: relaunched)
        showProject([name], apartFrom: inbox, in: relaunched)
        showInbox([name], in: relaunched)
        checkFormIsEmpty(in: relaunched)
        draftCleanup.draftWasDiscarded()
    }

    /// The stored task is deleted before Quick Entry is opened. Its draft must not bring it back:
    /// the panel used to compare the two only when it opened.
    @MainActor
    func testTaskDeletedAfterRestartStaysDeleted() {
        let draftCleanup = addQuickAddDraftCleanup()
        let deleted = "Cancel the newspaper"
        let next = "Collect the parcel"
        let app = launch(.interrupt)
        holdSave(of: deleted, in: app)
        end(app)

        let relaunched = launch(.reopen)
        showInbox([deleted], in: relaunched)
        relaunched.pressKey(.downArrow, modifierFlags: [])
        waitForValue(deleted, of: element("task-title-field", in: relaunched), "The task is selected")
        relaunched.pressKey(.delete, modifierFlags: .command)
        showInbox([], in: relaunched)
        saveFromEmptyForm(next, in: relaunched)
        showInbox([next], in: relaunched)
        end(relaunched)

        let last = launch(.reopen)
        showInbox([next], in: last)
        checkFormIsEmpty(in: last)
        draftCleanup.draftWasDiscarded()
    }

    /// The Services provider reads a private test pasteboard as the app launches. Only the
    /// edit made after the write may receive that text, never the task already on disk.
    @MainActor
    func testServicesTextJoinsOnlyTheUnsavedEditOnRestart() {
        let draftCleanup = addQuickAddDraftCleanup()
        let stored = "Call the plumber about the leak"
        let app = launch(.interrupt)
        let title = holdSave(of: stored, in: app)
        shorten(title, in: app)
        end(app)

        let reopened = XCUIApplication.launchMac(
            flags: ["--quick-add-recovery=reopen", "--quick-add-recovery-service"], resetsNavigation: false)
        let edited = "Call the plumber about the boiler"
        let panel = element("quick-entry", in: reopened)
        waitUntil("Services opened Quick Entry", in: reopened) { panel.exists }
        moveClearOfSystemAlert(panel, in: reopened)
        let field = panel.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        waitForValue(edited, of: field, "Services text follows the unsaved title once")
        clickAdd(in: reopened)
        showInbox([stored, edited], in: reopened)
        checkFormIsEmpty(in: reopened)
        draftCleanup.draftWasDiscarded()
    }

    // MARK: Interrupting

    /// Only the first launch starts clean. The later ones keep the draft, which a reset of the
    /// navigation would discard.
    @MainActor
    private func launch(_ store: Store) -> XCUIApplication {
        let app = XCUIApplication.launchMac(
            flags: ["--quick-add-recovery=\(store.rawValue)"], resetsNavigation: store == .interrupt)
        let project = element(Self.project.row, in: app)
        waitUntil("The sidebar lists the fixture's project", in: app) { project.exists }
        return app
    }

    /// Adds `name` in the Inbox and returns the title field once the task is on disk while its
    /// save still runs.
    @MainActor
    @discardableResult
    private func holdSave(of name: String, in app: XCUIApplication) -> XCUIElement {
        let title = openQuickEntry(in: app)
        app.typeText(name)
        waitForValue(name, of: title)
        // Listens before Return: the notification is posted once.
        let stored = XCTDarwinNotificationExpectation(notificationName: Self.storedNotification)
        app.pressKey(.return, modifierFlags: [])
        XCTAssertEqual(XCTWaiter.wait(for: [stored], timeout: UIWait.timeout), .completed, "The task is stored")
        XCTAssertTrue(title.exists, "The panel stays open: the save isn't confirmed")
        XCTAssertFalse(app.buttons["quick-add-cancel"].firstMatch.isEnabled, "The save still runs")
        return title
    }

    /// Delete only the suffix. Repeated Option presses can trigger a system-wide
    /// shortcut and move the keyboard focus out of the panel during the save.
    @MainActor
    private func shorten(_ title: XCUIElement, in app: XCUIApplication) {
        for _ in " about the leak" { app.pressKey(.delete, modifierFlags: []) }
        waitForValue("Call the plumber", of: title, "The title can be edited during the save")
    }

    /// Ends the app as a crash or Force Quit does. It writes typing half a second later at the
    /// latest, and nothing when it is killed, so the last edit gets the time to be written.
    @MainActor
    private func end(_ app: XCUIApplication) {
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "The app ended")
    }

    // MARK: Checking

    /// Opens the Inbox, which lists each of `titles` once and nothing else.
    /// - Returns: The identifiers of its rows.
    @MainActor
    @discardableResult
    private func showInbox(_ titles: [String], in app: XCUIApplication) -> Set<String> {
        app.pressKey("1", modifierFlags: .command)  // View › Inbox
        return waitForRows(titles, of: "The Inbox", in: app)
    }

    /// Opens the project, which lists each of `titles` once and nothing else. Its rows are none
    /// of `inbox`, which can have a task with the same title.
    @MainActor
    private func showProject(_ titles: [String], apartFrom inbox: Set<String>, in app: XCUIApplication) {
        let row = element(Self.project.row, in: app)
        if !row.isHittable { moveClearOfSystemAlert(app.windows.firstMatch, in: app) }
        guard waitUntil("The project can be clicked", in: app, { row.exists && row.isHittable }) else { return }
        row.click()
        waitForRows(titles, of: Self.project.name, apartFrom: inbox, in: app)
    }

    @MainActor
    @discardableResult
    private func waitForRows(
        _ titles: [String], of list: String, apartFrom others: Set<String> = [], in app: XCUIApplication
    ) -> Set<String> {
        var shown: [String: [String]] = [:]
        waitUntil("\(list) lists \(titles) once each, last read: \(shown)", in: app) {
            guard let window = try? app.windows.firstMatch.snapshot() else { return false }
            // A row and what is in it can share the identifier: one row, however many elements.
            let rows = nodes(in: window).filter { $0.identifier.hasPrefix("task-row-") }
            shown = Dictionary(grouping: rows, by: { $0.identifier }).mapValues { row in row.map { $0.label } }
            guard others.isDisjoint(with: shown.keys) else { return false }
            // The longest first: one title can begin like another.
            var left = Array(shown.values)
            for title in titles.sorted(by: { $0.count > $1.count }) {
                guard let row = left.firstIndex(where: { $0.contains { $0.hasPrefix(title) } }) else { return false }
                left.remove(at: row)
            }
            return left.isEmpty
        }
        return Set(shown.keys)
    }

    /// Quick Entry opens without text, and saves `name` as a new task.
    @MainActor
    private func saveFromEmptyForm(_ name: String, in app: XCUIApplication) {
        let title = openQuickEntry(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "Quick Entry opens without the stored text")
        app.typeText(name)
        waitForValue(name, of: title)
        app.pressKey(.return, modifierFlags: [])
        waitUntilPanelCloses(in: app)
    }

    /// Quick Entry opens without text, so Esc closes it without asking.
    @MainActor
    private func checkFormIsEmpty(in app: XCUIApplication) {
        _ = openQuickEntry(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "Nothing is offered again")
        app.pressKey(.escape, modifierFlags: [])
        waitUntilPanelCloses(in: app)
    }

    /// `node` and everything in it.
    @MainActor
    private func nodes(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [node] + node.children.flatMap { nodes(in: $0) }
    }

    // MARK: Controls

    /// Chooses File › Quick Entry and returns the title field once it has the keyboard focus.
    @MainActor
    private func openQuickEntry(in app: XCUIApplication) -> XCUIElement {
        app.menuBars.menuBarItems["File"].click()
        let item = app.menuItems["Quick Entry"]
        waitUntil("The File menu has Quick Entry", in: app) { item.exists }
        item.click()

        let panel = element("quick-entry", in: app)
        waitUntil("File › Quick Entry opens the panel", in: app) { panel.exists }
        moveClearOfSystemAlert(panel, in: app)
        let title = panel.descendants(matching: .any).matching(identifier: "quick-add-title").firstMatch
        waitUntil("The title has the keyboard focus", in: app) {
            title.exists && (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        return title
    }

    /// Chooses the fixture's project in the panel's Add to menu.
    @MainActor
    private func chooseProject(in app: XCUIApplication) {
        let target = element("quick-add-target", in: app)
        guard waitUntil("Add to can be clicked", in: app, { target.exists && target.isHittable }) else { return }
        target.click()
        let name = Self.project.name
        let named = app.menuItems.matching(NSPredicate(format: "title == %@ OR label == %@", name, name))
        var item: XCUIElement?
        waitUntil("Add to lists \(name)", in: app) {
            // Not one of the menu bar's closed menus.
            item = named.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
            return item != nil
        }
        item?.click()
        waitForProjectAsTarget(in: app)
    }

    @MainActor
    private func waitForProjectAsTarget(in app: XCUIApplication) {
        let target = element("quick-add-target", in: app)
        waitUntil("The task goes to \(Self.project.name)", in: app) {
            guard let shown = try? target.snapshot() else { return false }
            return [shown.label, shown.title, shown.value as? String ?? ""].contains { $0.contains(Self.project.name) }
        }
    }

    @MainActor
    private func clickAdd(in app: XCUIApplication) {
        let add = app.buttons["quick-add-save"].firstMatch
        guard waitUntil("Add can be clicked", in: app, { add.exists && add.isEnabled && add.isHittable })
        else { return }
        add.click()
        waitUntilPanelCloses(in: app)
    }

    @MainActor
    private func waitUntilPanelCloses(in app: XCUIApplication) {
        let panel = element("quick-entry", in: app)
        waitUntil("The panel closes", in: app) { !panel.exists }
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
