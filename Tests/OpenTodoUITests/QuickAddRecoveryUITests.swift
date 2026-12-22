import XCTest

#if os(iOS)
/// Quick Add when the app ends after a new task was stored and before the app knew (issue #59),
/// on iPhone in English. The task is on disk, and so is its draft: the next launch must neither
/// lose what the user typed nor add the task twice.
///
/// The app runs on `QuickAddRecoveryFixture`: the account's own repository on a database that
/// outlives the launch, without a server. Sample data is in memory and can't show this.
/// QuickAddProcessExitTests and LiveQuickAddRelaunchTests cover the model below the app.
final class QuickAddRecoveryUITests: XCTestCase {
    /// `QuickAddRecoveryFixture.storedNotification`, which this target can't import.
    private static let storedNotification = "dayline.fixture.quick-add-stored"

    /// What the app finds on disk.
    private enum Store: String {
        /// No tasks. A new one is stored, but its save is never confirmed.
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
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([interrupted], in: relaunched)

        // Not under the interrupted task's IDs, which would change that task or add nothing.
        let title = openQuickAdd(in: relaunched)
        XCTAssertFalse(relaunched.buttons["quick-add-save"].isEnabled, "Quick Add opens without the stored text")
        relaunched.typeText(next)
        waitForValue(next, of: title)
        relaunched.buttons["quick-add-save"].tap()
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([interrupted, next], in: relaunched)
        waitForUnsentChanges(2, in: relaunched)
        draftCleanup.draftWasDiscarded()
    }

    /// The title is shortened while the save is unanswered. That is not what was stored, so it
    /// comes back, and Add saves it once, next to the stored task.
    @MainActor
    func testTitleShortenedDuringInterruptedSaveIsSavedOnceOnItsOwn() {
        let draftCleanup = addQuickAddDraftCleanup()
        let stored = "Call the plumber about the leak"
        let shortened = "Call the plumber"
        let app = launch(.interrupt)
        let title = holdSave(of: stored, in: app)
        waitForFocus(on: title, in: app)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: stored.count - shortened.count))
        waitForValue(shortened, of: title, "The title can be edited during the save")
        end(app)

        let relaunched = launch(.reopen)
        let restored = element("quick-add-title", in: relaunched)
        waitUntil("Quick Add opens again with the edited draft", in: relaunched) { restored.exists }
        waitForValue(shortened, of: restored, "The edit is restored")
        let add = relaunched.buttons["quick-add-save"].firstMatch
        guard waitForStableControl(add, "Add can be tapped", in: relaunched) else { return }
        add.tap()
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([stored, shortened], in: relaunched)
        end(relaunched)

        // This save was confirmed: nothing is offered or added again.
        let last = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: last)
        waitForInbox([stored, shortened], in: last)
        waitForUnsentChanges(2, in: last)
        draftCleanup.draftWasDiscarded()
    }

    /// Only the destination changed after the write. A matching title alone does not
    /// identify a confirmed draft, even when both tasks have exactly the same title.
    @MainActor
    func testChangingProjectDuringInterruptedSaveKeepsBothDestinations() {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch(.interrupt)
        let project = "Workshop"
        let task = "Buy batteries"
        selectTab("Projects", in: app)
        let create = app.buttons["projects-empty-new-project"].firstMatch
        guard waitForStableControl(create, "Can create the first project", in: app) else { return }
        create.tap()
        let name = app.textFields["structure-name-field"].firstMatch
        XCTAssertTrue(name.waitForPresence(timeout: 8))
        name.tap()
        name.typeText(project)
        waitForValue(project, of: name)
        app.buttons["structure-save"].firstMatch.tap()
        XCTAssertTrue(name.waitForNonExistence(timeout: 8))

        holdSave(of: task, in: app)
        let target = element("quick-add-target", in: app)
        target.tap()
        let choice = app.buttons.matching(NSPredicate(format: "label == %@", project)).firstMatch
        XCTAssertTrue(choice.waitForPresence(timeout: 8))
        choice.tap()
        guard waitUntil("The new destination is selected", in: app, { target.label == "Add to: Workshop" })
        else { return }
        end(app)

        let restored = launch(.reopen)
        let title = element("quick-add-title", in: restored)
        XCTAssertTrue(title.waitForPresence(timeout: 10))
        waitForValue(task, of: title)
        let destination = element("quick-add-target", in: restored)
        guard
            waitUntil(
                "The project survives the restart", in: restored,
                {
                    destination.exists && destination.label == "Add to: Workshop"
                })
        else { return }
        let add = restored.buttons["quick-add-save"].firstMatch
        guard waitForStableControl(add, "Add can be tapped", in: restored) else { return }
        add.tap()
        waitUntilQuickAddStaysClosed(in: restored)
        end(restored)

        let last = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: last)
        waitForInbox([task], in: last)
        selectTab("Projects", in: last)
        let row = last.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'project-row-' AND label CONTAINS %@", project)
        ).firstMatch
        guard waitForStableControl(row, "The project can be opened", in: last) else { return }
        row.tap()
        let tasks = last.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", task))
        XCTAssertTrue(tasks.firstMatch.waitForPresence(timeout: 8))
        XCTAssertEqual(tasks.count, 1)
        selectTab("Inbox", in: last)
        waitForUnsentChanges(3, in: last)  // The new project and the two tasks.
        draftCleanup.draftWasDiscarded()
    }

    // MARK: Interrupting

    /// Only the first launch starts clean. The later ones keep the draft, which a reset of the
    /// navigation would discard.
    @MainActor
    private func launch(_ store: Store) -> XCUIApplication {
        XCUIApplication.launchWithFixtures(
            flags: ["--quick-add-recovery=\(store.rawValue)"], resetsNavigation: store == .interrupt)
    }

    /// Adds `name` in the Inbox and returns once the task is on disk while its save still runs.
    @MainActor
    @discardableResult
    private func holdSave(of name: String, in app: XCUIApplication) -> XCUIElement {
        selectTab("Inbox", in: app)
        let title = openQuickAdd(in: app)
        app.typeText(name)
        waitForValue(name, of: title)
        // Listens before the tap: the notification is posted once.
        let stored = XCTDarwinNotificationExpectation(notificationName: Self.storedNotification)
        app.buttons["quick-add-save"].tap()
        XCTAssertEqual(XCTWaiter.wait(for: [stored], timeout: UIWait.timeout), .completed, "The task is stored")
        XCTAssertTrue(title.exists, "Quick Add stays open: the save isn't confirmed")
        XCTAssertFalse(app.buttons["quick-add-cancel"].isEnabled, "The save still runs")
        return title
    }

    /// As when the user swipes the app away: it leaves the foreground, which writes the draft and
    /// the open tab, then it is killed.
    @MainActor
    private func end(_ app: XCUIApplication) {
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
            "The app went to the background")
        app.terminate()
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 10), "The app ended")
    }

    // MARK: Checking

    /// The draft of a stored task can show for a moment before it is dropped, so Quick Add has to
    /// be closed for two seconds in a row.
    @MainActor
    private func waitUntilQuickAddStaysClosed(in app: XCUIApplication) {
        let title = element("quick-add-title", in: app)
        let open = app.buttons["quick-add-open"].firstMatch
        var closedSince: TimeInterval?
        waitUntil("Quick Add stays closed", in: app) {
            guard !title.exists, open.exists, open.isHittable else {
                closedSince = nil
                return false
            }
            let now = ProcessInfo.processInfo.systemUptime
            let since = closedSince ?? now
            closedSince = since
            return now - since >= 2
        }
    }

    /// The Inbox lists each of `titles` once, in any order.
    @MainActor
    private func waitForInbox(_ titles: [String], in app: XCUIApplication) {
        selectTab("Inbox", in: app)
        var shown: [String] = []
        waitUntil("The Inbox lists \(titles) once each, last read: \(shown)", in: app) {
            guard let screen = try? app.snapshot() else { return false }
            shown = nodes(in: screen).filter { $0.identifier.hasPrefix("task-row-") }.map { $0.label }
                .filter { label in titles.contains { label.hasPrefix($0) } }
            // The longest first: one title can begin like another.
            var left = shown
            for title in titles.sorted(by: { $0.count > $1.count }) {
                guard let row = left.firstIndex(where: { $0.hasPrefix(title) }) else { return false }
                left.remove(at: row)
            }
            return left.isEmpty
        }
    }

    /// Settings › Sync counts `count` changes that no server has: one for each task, however
    /// often Add was tapped or the app was started.
    @MainActor
    private func waitForUnsentChanges(_ count: Int, in app: XCUIApplication) {
        let account = app.buttons["account-button"].firstMatch
        guard waitForStableControl(account, "The account button can be tapped", in: app) else { return }
        account.tap()
        let sync = app.buttons["settings-page-sync"].firstMatch
        guard waitForStableControl(sync, "Settings lists Sync", in: app) else { return }
        sync.tap()
        var shown: [[String]] = []
        waitUntil("Sync shows \(count) changes waiting to send, last read: \(shown)", in: app) {
            guard let screen = try? app.snapshot() else { return false }
            // A row can be one element or a name and its value. The Status row can say "Waiting
            // to send", too.
            shown = nodes(in: screen).filter { $0.elementType == .cell }.map { texts(in: $0) }.filter { row in
                row.contains { $0.contains("Waiting to send") } && !row.contains { $0.contains("Status") }
            }
            guard shown.count == 1 else { return false }
            let numbers = shown[0].flatMap { text in text.split { !$0.isNumber } }
            return Set(numbers) == [Substring(String(count))]
        }
    }

    /// The labels and values in `node`.
    @MainActor
    private func texts(in node: any XCUIElementSnapshot) -> [String] {
        nodes(in: node).flatMap { [$0.label, $0.value as? String ?? ""] }.filter { !$0.isEmpty }
    }

    /// `node` and everything in it.
    @MainActor
    private func nodes(in node: any XCUIElementSnapshot) -> [any XCUIElementSnapshot] {
        [node] + node.children.flatMap { nodes(in: $0) }
    }

    // MARK: Controls

    /// Taps Add task and returns the title field once it has the keyboard focus.
    @MainActor
    private func openQuickAdd(in app: XCUIApplication) -> XCUIElement {
        let title = tapAddTask(in: app)
        waitForFocus(on: title, in: app)
        return title
    }

    @MainActor
    private func waitForFocus(on title: XCUIElement, in app: XCUIApplication) {
        waitUntil("The title has the keyboard focus", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let inTabBar = app.tabBars.buttons[name].firstMatch
        let tab = inTabBar.waitForPresence(timeout: 5) ? inTabBar : app.buttons[name].firstMatch
        guard waitForStableControl(tab, "The \(name) tab can be tapped", in: app) else { return }
        tab.tap()
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
