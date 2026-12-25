import XCTest

#if os(iOS)
/// Quick Add when the app ends after a new task was stored and before the app knew (issue #59),
/// on iPhone in English. The task is on disk, and so is its draft: the next launch must neither
/// lose what the user typed nor add the task twice.
///
/// The app runs on `QuickAddRecoveryFixture`: the account's own repository on a database that
/// outlives the launch, without a server. One queued change creates the Errands project.
/// Sample data is in memory and can't show this. The tests of a section and a label start with
/// both, and one launch finds one of them deleted.
/// QuickAddProcessExitTests and LiveQuickAddRelaunchTests cover the model below the app.
final class QuickAddRecoveryUITests: XCTestCase {
    /// `QuickAddRecoveryFixture.storedNotification`, which this target can't import.
    private static let storedNotification = "dayline.fixture.quick-add-stored"

    /// What the app finds on disk.
    private enum Store: String {
        /// No tasks. A new one is stored, but its save is never confirmed.
        case interrupt
        /// As `interrupt`, with an empty section, Market, in Errands and a label, home.
        case interruptDetails = "interrupt-details"
        /// What the last launch left.
        case reopen
        /// What the last launch left, but Market was deleted since.
        case reopenWithoutSection = "reopen-without-section"
        /// What the last launch left, but the label home was deleted since.
        case reopenWithoutLabel = "reopen-without-label"

        var startsClean: Bool { self == .interrupt || self == .interruptDetails }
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
        guard typeBeforeTap(next, into: title, in: relaunched), tapAdd(in: relaunched) else { return }
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([interrupted, next], in: relaunched)
        waitForUnsentChanges(3, in: relaunched)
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
        guard tapAdd(in: relaunched) else { return }
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([stored, shortened], in: relaunched)
        end(relaunched)

        // This save was confirmed: nothing is offered or added again.
        let last = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: last)
        waitForInbox([stored, shortened], in: last)
        waitForUnsentChanges(3, in: last)
        draftCleanup.draftWasDiscarded()
    }

    /// Only the destination changed after the write. A matching title alone does not
    /// identify a confirmed draft, even when both tasks have exactly the same title.
    @MainActor
    func testChangingProjectDuringInterruptedSaveKeepsBothDestinations() {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch(.interrupt)
        let project = "Errands"
        let task = "Buy batteries"
        holdSave(of: task, in: app)
        // The sheet can still move as the software keyboard returns after typing.
        let target = element("quick-add-target", in: app)
        guard waitForStableControl(target, "The target menu can be opened", in: app) else { return }
        target.tap()
        let choice = app.buttons.matching(NSPredicate(format: "label == %@", project)).firstMatch
        guard waitUntil("The menu offers \(project)", in: app, timeout: 8, { choice.exists && choice.isHittable })
        else { return }
        choice.tap()
        guard waitUntil("The new destination is selected", in: app, { target.label == "Add to: \(project)" })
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
                    destination.exists && destination.label == "Add to: \(project)"
                })
        else { return }
        guard tapAdd(in: restored) else { return }
        waitUntilQuickAddStaysClosed(in: restored)
        end(restored)

        let last = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: last)
        waitForInbox([task], in: last)
        selectTab("Projects", in: last)
        let row = element("project-row-errands", in: last)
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

    @MainActor
    private func interruptLabelledTaskInMarket() {
        let line = "Buy @home batteries"
        let app = launch(.interruptDetails)
        let title = openMarketEditor(in: app)
        app.typeText(line)
        waitForValue(line, of: title)
        waitForHomeLabel(in: app)
        holdSave(from: title, in: app) { app.typeText("\n") }
        end(app)
    }

    /// Losing the section after the write must not bring the unchanged draft back.
    @MainActor
    func testDeletedSectionDoesNotReviveAnUnchangedDraft() {
        let draftCleanup = addQuickAddDraftCleanup()
        interruptLabelledTaskInMarket()
        let relaunched = launch(.reopenWithoutSection)
        waitUntilQuickAddStaysClosed(in: relaunched)
        openErrands(in: relaunched)
        waitForTasks(["Buy batteries"], of: "Errands", in: relaunched)
        XCTAssertFalse(element("section-heading-market", in: relaunched).exists)
        selectTab("Inbox", in: relaunched)
        waitForUnsentChanges(5, in: relaunched)  // Project, section, label, task, section deletion.
        draftCleanup.draftWasDiscarded()
    }

    /// A section and a label are part of what was stored: a draft with both is recognised as the
    /// stored task and dropped.
    @MainActor
    func testInterruptedSaveInSectionWithLabelIsNotOfferedAgain() {
        let draftCleanup = addQuickAddDraftCleanup()
        interruptLabelledTaskInMarket()

        let relaunched = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: relaunched)
        openErrands(in: relaunched)
        let market = element("section-heading-market", in: relaunched)
        waitUntil("The task is in Market", in: relaunched) { market.exists && market.label == "Market, 1 open task" }
        waitForTasks(["Buy batteries"], of: "Errands", in: relaunched)
        let labelled = relaunched.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label CONTAINS 'Labels: home'"))
        XCTAssertTrue(labelled.firstMatch.waitForPresence(timeout: 8), "The task has its label")
        selectTab("Inbox", in: relaunched)
        waitForUnsentChanges(4, in: relaunched)  // The project, the section, the label and the task.
        draftCleanup.draftWasDiscarded()
    }

    /// The section is deleted before the edited draft comes back. Add refuses it, keeps the text
    /// and writes nothing, until the user chooses another target.
    @MainActor
    func testSectionDeletedAfterInterruptedSaveNeedsAnotherTarget() {
        let draftCleanup = addQuickAddDraftCleanup()
        let stored = "Buy batteries for the torch"
        let shortened = "Buy batteries"
        let app = launch(.interruptDetails)
        let title = openMarketEditor(in: app)
        app.typeText(stored)
        waitForValue(stored, of: title)
        holdSave(from: title, in: app) { app.typeText("\n") }
        shorten(title, from: stored, to: shortened, in: app)
        end(app)

        let relaunched = launch(.reopenWithoutSection)
        let restored = element("quick-add-title", in: relaunched)
        waitUntil("Quick Add opens again with the edited draft", in: relaunched) { restored.exists }
        waitForValue(shortened, of: restored, "The edit is restored")
        let target = element("quick-add-target", in: relaunched)
        waitUntil("The draft still names its section", in: relaunched) {
            target.exists && target.label == "Add to: Errands › Market"
        }
        guard tapAdd(in: relaunched) else { return }
        let refusal = element("quick-add-error", in: relaunched)
        waitUntil("Add says that the section is unavailable", in: relaunched) {
            refusal.exists && refusal.label.contains("This section is unavailable")
        }
        waitForValue(shortened, of: restored, "The refused text is kept")

        guard chooseInbox(in: relaunched), tapAdd(in: relaunched) else { return }
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([shortened], in: relaunched)
        end(relaunched)

        // The first task lost only its section. Nothing is offered or added again.
        let last = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: last)
        waitForInbox([shortened], in: last)
        openErrands(in: last)
        waitForTasks([stored], of: "Errands", in: last)
        XCTAssertFalse(element("section-heading-market", in: last).exists, "The section stays deleted")
        selectTab("Inbox", in: last)
        // The project, the section, the label, two tasks and the deletion.
        waitForUnsentChanges(6, in: last)
        draftCleanup.draftWasDiscarded()
    }

    /// The label is deleted before the edited draft comes back. Its words set nothing any more:
    /// Quick Add says so and saves them as part of the title.
    @MainActor
    func testLabelDeletedAfterInterruptedSaveStaysAsText() {
        let draftCleanup = addQuickAddDraftCleanup()
        let line = "Call @home plumber about the leak"
        let shortened = "Call @home plumber"
        let stored = "Call plumber about the leak"
        let app = launch(.interruptDetails)
        selectTab("Inbox", in: app)
        let title = openQuickAdd(in: app)
        guard typeBeforeTap(line, into: title, in: app) else { return }
        waitForHomeLabel(in: app)
        holdSave(from: title, in: app) { _ = tapAdd(in: app) }
        shorten(title, from: line, to: shortened, in: app)
        end(app)

        let relaunched = launch(.reopenWithoutLabel)
        let restored = element("quick-add-title", in: relaunched)
        waitUntil("Quick Add opens again with the edited draft", in: relaunched) { restored.exists }
        waitForValue(shortened, of: restored, "The edit is restored")
        let hint = element("quick-add-label-hint", in: relaunched)
        let chip = element("quick-add-labels", in: relaunched)
        waitUntil("Quick Add says that no label matches", in: relaunched) {
            hint.exists && hint.label.contains("@home") && !chip.exists
        }
        guard tapAdd(in: relaunched) else { return }
        waitUntilQuickAddStaysClosed(in: relaunched)
        waitForInbox([stored, shortened], in: relaunched)
        end(relaunched)

        // Nothing is offered or added again.
        let last = launch(.reopen)
        waitUntilQuickAddStaysClosed(in: last)
        waitForInbox([stored, shortened], in: last)
        // The project, the section, the label, two tasks and the deletion.
        waitForUnsentChanges(6, in: last)
        draftCleanup.draftWasDiscarded()
    }

    // MARK: Interrupting

    /// Only the first launch starts clean. The later ones keep the draft, which a reset of the
    /// navigation would discard.
    @MainActor
    private func launch(_ store: Store) -> XCUIApplication {
        XCUIApplication.launchWithFixtures(
            flags: ["--quick-add-recovery=\(store.rawValue)"], resetsNavigation: store.startsClean)
    }

    /// Adds `name` in the Inbox and returns once the task is on disk while its save still runs.
    @MainActor
    @discardableResult
    private func holdSave(of name: String, in app: XCUIApplication) -> XCUIElement {
        selectTab("Inbox", in: app)
        let title = openQuickAdd(in: app)
        guard typeBeforeTap(name, into: title, in: app) else { return title }
        holdSave(from: title, in: app) { _ = tapAdd(in: app) }
        return title
    }

    /// Saves what `title` holds with `save` and returns once the task is on disk while its save
    /// still runs.
    @MainActor
    private func holdSave(from title: XCUIElement, in app: XCUIApplication, by save: () -> Void) {
        // Listens before the save: the notification is posted once.
        let stored = XCTDarwinNotificationExpectation(notificationName: Self.storedNotification)
        save()
        let result = XCTWaiter.wait(for: [stored], timeout: UIWait.timeout)
        // The wait is over. This only puts the state, the screen and the element tree in the failure.
        let what = "The task is stored within \(Int(UIWait.timeout)) s of Add or Return"
        guard waitUntil("\(what) (\(saveState(in: app)))", in: app, timeout: 0, { result == .completed })
        else { return }
        XCTAssertTrue(title.exists, "Quick Add stays open: the save isn't confirmed")
        XCTAssertFalse(app.buttons["quick-add-cancel"].isEnabled, "The save still runs")
    }

    /// What Quick Add shows when the task was not stored, from one element tree. Cancel is off
    /// only while a save runs: with it on and no refusal, the app most likely never got Add or
    /// Return.
    @MainActor
    private func saveState(in app: XCUIApplication) -> String {
        let shown: [any XCUIElementSnapshot]
        do {
            shown = try nodes(in: app.snapshot())
        } catch {
            return "no element tree: \(error.localizedDescription)"
        }
        func node(_ identifier: String) -> (any XCUIElementSnapshot)? {
            shown.first { $0.identifier == identifier }
        }
        func button(_ identifier: String) -> String {
            node(identifier).map { "\($0.isEnabled ? "on" : "off") at \($0.frame)" } ?? "missing"
        }
        let title = (node("quick-add-title")?.value as? String)?.debugDescription ?? "missing"
        let refusal = node("quick-add-error")?.label ?? "none"
        let keyboard = shown.first { $0.elementType == .keyboard }.map { "at \($0.frame)" } ?? "missing"
        return "title \(title), Add \(button("quick-add-save")), Cancel \(button("quick-add-cancel")), "
            + "refusal \(refusal), keyboard \(keyboard)"
    }

    /// Deletes the end of the title while its save runs: `line` becomes `shortened`.
    @MainActor
    private func shorten(
        _ title: XCUIElement, from line: String, to shortened: String, in app: XCUIApplication
    ) {
        waitForFocus(on: title, in: app)
        app.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: line.count - shortened.count))
        waitForValue(shortened, of: title, "The title can be edited during the save")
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
        waitForTasks(titles, of: "The Inbox", in: app)
    }

    /// `list`, which is open, shows each of `titles` once, in any order.
    @MainActor
    private func waitForTasks(_ titles: [String], of list: String, in app: XCUIApplication) {
        var shown: [String] = []
        waitUntil("\(list) lists \(titles) once each, last read: \(shown)", in: app) {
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

    /// Opens Errands from the Inbox: a tap on the tab that is open already would leave the
    /// project. A relaunch can find Errands open in its tab.
    @MainActor
    private func openErrands(in app: XCUIApplication) {
        selectTab("Inbox", in: app)
        selectTab("Projects", in: app)
        let row = element("project-row-errands", in: app)
        let menu = app.buttons["project-more-menu"].firstMatch
        guard waitUntil("The Projects tab shows Errands", in: app, { row.exists || menu.exists }), !menu.exists,
            waitForStableControl(row, "The project can be opened", in: app)
        else { return }
        row.tap()
        waitUntil("Errands opens", in: app) { menu.exists }
    }

    /// Opens the inline Quick Add of Market and returns its title field once it has the
    /// keyboard focus.
    @MainActor
    private func openMarketEditor(in app: XCUIApplication) -> XCUIElement {
        openErrands(in: app)
        let title = element("quick-add-title", in: app)
        let add = element("section-add-market", in: app)
        guard waitForStableControl(add, "Market's Add Task can be tapped", in: app) else { return title }
        add.tap()
        waitUntil("Market's Quick Add opens", in: app) { title.exists }
        waitForFocus(on: title, in: app)
        XCTAssertEqual(element("quick-add-target", in: app).label, "Add to: Errands › Market")
        return title
    }

    /// The typed `@home` was read as the label.
    @MainActor
    private func waitForHomeLabel(in app: XCUIApplication) {
        let chip = element("quick-add-labels", in: app)
        waitUntil("Quick Add reads the label", in: app) { chip.exists && chip.label == "Labels: home" }
    }

    @MainActor
    private func tapAdd(in app: XCUIApplication) -> Bool {
        let add = app.buttons["quick-add-save"].firstMatch
        guard waitForStableControl(add, "Add can be tapped", in: app) else { return false }
        add.tap()
        return true
    }

    /// Chooses the Inbox in the target menu. The tab bar behind the sheet has a button of that
    /// name, too: only the menu's can be tapped.
    @MainActor
    private func chooseInbox(in app: XCUIApplication) -> Bool {
        let target = element("quick-add-target", in: app)
        guard waitForStableControl(target, "The target menu can be opened", in: app) else { return false }
        target.tap()
        let named = app.buttons.matching(NSPredicate(format: "label == 'Inbox'"))
        var choice: XCUIElement?
        waitUntil("The menu offers the Inbox", in: app) {
            choice = named.allElementsBoundByIndex.first { $0.isHittable }
            return choice != nil
        }
        choice?.tap()
        return waitUntil("The Inbox is selected", in: app) { target.label == "Add to: Inbox" }
    }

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

    /// Types `text` into the empty `title`, which has the keyboard focus, and returns once a
    /// control of Quick Add can be tapped again: the keyboard is back where it was before.
    ///
    /// XCUITest types on a virtual hardware keyboard. On some Macs iOS puts the keyboard on
    /// screen away for it and brings it back about 1.1 s after the last letter, and the sheet
    /// moves down and up with it. A tap just then is lost, or hits the keyboard's Return key.
    /// Add alone can't tell: it also rests while the keyboard is away. The same as in
    /// `RevokedTaskDefaultUITests`. Return needs none of this: it is typed, not tapped.
    @MainActor
    private func typeBeforeTap(_ text: String, into title: XCUIElement, in app: XCUIApplication) -> Bool {
        guard let keyboardWasUp = waitForRestingKeyboard(in: app) else { return false }
        app.typeText(text)
        return waitForValue(text, of: title) && waitForKeyboard(up: keyboardWasUp, in: app)
    }

    /// Waits, before typing, until the keyboard and the sheet rest.
    /// - Returns: Whether the keyboard is on screen, for ``waitForKeyboard(up:in:)``, or `nil`
    ///   after a failure. Some simulators keep it away all the time.
    @MainActor
    private func waitForRestingKeyboard(in app: XCUIApplication) -> Bool? {
        let add = app.buttons["quick-add-save"].firstMatch
        var isUp = false
        var previous: CGRect?
        let rests = waitUntil("The keyboard and Quick Add rest before typing", in: app) {
            let wasUp = isUp
            isUp = isKeyboardUp(in: app)
            let frame = add.frame
            defer { previous = frame }
            return !frame.isEmpty && frame == previous && isUp == wasUp
        }
        return rests ? isUp : nil
    }

    @MainActor
    private func waitForKeyboard(up wasUp: Bool, in app: XCUIApplication) -> Bool {
        waitUntil("The keyboard is \(wasUp ? "back" : "still away") after typing", in: app) {
            isKeyboardUp(in: app) == wasUp
        }
    }

    /// XCUITest can list a strip of the keyboard, or one below the screen, while it is away.
    @MainActor
    private func isKeyboardUp(in app: XCUIApplication) -> Bool {
        let keyboard = app.keyboards.firstMatch
        guard keyboard.exists else { return false }
        let frame = keyboard.frame
        return frame.height > 100 && frame.maxY <= app.frame.maxY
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
