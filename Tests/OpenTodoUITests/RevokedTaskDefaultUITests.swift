import XCTest

#if os(iOS)
/// The workspace chosen as Default for New Tasks goes away (issue #59, checklist 2A).
///
/// The app runs on the regular picker's sample servers, Alpha and Beta, which use the same
/// workspace, project and task IDs. The default is Alpha's Team. When the account loses it,
/// Alpha's Personal and Beta's Team are the two workspaces it could be mistaken for.
/// QuickAddWorkspaceDraftTests, WorkspaceViewsTests and ServerViewStoreTests cover the rules
/// below the app.
final class RevokedTaskDefaultUITests: XCTestCase {
    /// `SwitchingFixture.revokeTeamNotification`, which this target can't import.
    private static let revokeTeamNotification = "dayline.fixture.revoke-alpha-team"

    override func setUp() {
        continueAfterFailure = false
    }

    /// New Task opens Quick Add for the default, and Team goes away while a task is typed. Add
    /// refuses, keeps the text and writes nothing until the user moves the draft. From then on
    /// New Task asks for a destination.
    @MainActor
    func testLostDefaultKeepsTheTextAndIsNeverReplaced() {
        let app = XCUIApplication.launchWithFixtures(
            flags: ["--switching-fixture", "--two-workspaces", "--revocable-alpha-team"])
        let line = "Return the projector"
        let title = element("quick-add-title", in: app)
        let destination = app.buttons["capture-destination"].firstMatch
        let refusal = element("quick-add-error", in: app)
        let added = rows("task-row-", titled: line, in: app)

        // Four workspaces are listed, so only the default lets New Task skip its question.
        guard openCombinedLists(showing: element("combined-task-account:switch-qa-Alpha-team-inbox", in: app), in: app),
            chooseDefault("Alpha · Team", in: app), tapNewTask(in: app),
            waitUntil(
                "New Task opens Quick Add for the default", in: app,
                { title.exists && title.isEnabled && isAlphasTeam(destination) }),
            waitForFocus(on: title, in: app), let keyboardWasUp = waitForRestingKeyboard(in: app)
        else { return }
        app.typeText(line)
        waitForValue(line, of: title)

        // Team goes away under the open sheet.
        revokeAlphaTeam()
        let what = "Quick Add says that Team is gone and names no other workspace"
        guard waitUntil(what, in: app, { refusesTeam(refusal, for: destination) }) else { return }
        waitForValue(line, of: title, "The text stays when the workspace goes away")

        // Add changes none of that.
        guard waitForKeyboard(up: keyboardWasUp, in: app), tapAdd(in: app),
            waitUntil("Add is refused", in: app, { refusesTeam(refusal, for: destination) })
        else { return }
        waitForValue(line, of: title, "The refused text is kept")

        // The moved draft keeps its IDs, so a task that Add wrote anyway could pass for the one
        // saved below. The longer text tells them apart.
        let edited = line + " and its cable"
        guard waitForFocus(on: title, in: app), let keyboardWasUpForEdit = waitForRestingKeyboard(in: app)
        else { return }
        app.typeText(" and its cable")
        waitForValue(edited, of: title, "The refused text can be edited")

        // The user moves the draft to the Inbox that is left and adds it.
        guard waitForKeyboard(up: keyboardWasUpForEdit, in: app), moveToInbox(below: refusal, in: app),
            waitUntil(
                "The draft belongs to Alpha's Personal", in: app,
                {
                    !refusal.exists && destination.exists && destination.label.contains("Alpha")
                        && destination.label.contains("Personal")
                })
        else { return }
        waitForValue(edited, of: title, "The text moves along")
        guard tapAdd(in: app), waitUntil("Quick Add closes", in: app, { !title.exists }) else { return }
        selectTab("Inbox", in: app)
        let isAddedOnce = waitUntil("Alpha's Inbox lists only the edited task", in: app) {
            added.count == 1 && added.firstMatch.label.hasPrefix(edited)
        }
        guard isAddedOnce else { return }

        // The default is gone, and New Task asks among what is left.
        let alphaRow = rows("combined-task-account:switch-qa-Alpha-", titled: line, in: app).firstMatch
        guard openCombinedLists(showing: alphaRow, in: app), tapNewTask(in: app) else { return }
        let betaTeam = buttons(labelled: "Beta · Team", in: app).firstMatch
        guard waitUntil("New Task asks for a destination", in: app, { betaTeam.exists && betaTeam.isHittable })
        else { return }
        XCTAssertFalse(title.exists, "No other workspace has become the default")
        for left in ["Alpha · Personal", "Beta · Personal"] {
            XCTAssertTrue(buttons(labelled: left, in: app).firstMatch.exists, "\(left) is offered")
        }
        XCTAssertFalse(buttons(labelled: "Alpha · Team", in: app).firstMatch.exists, "The lost default is not offered")

        // Beta's Team has the ID of the lost workspace. It opens empty, and has got nothing.
        betaTeam.tap()
        let opensBeta = waitUntil("Quick Add opens for Beta's Team", in: app) {
            title.exists && title.isEnabled && destination.exists && destination.isEnabled
                && destination.label.contains("Beta") && destination.label.contains("Team")
        }
        guard opensBeta else { return }
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "Quick Add opens without the earlier text")
        let cancel = app.buttons["quick-add-cancel"].firstMatch
        guard waitForStableControl(cancel, "Quick Add can be closed", in: app) else { return }
        cancel.tap()
        let neighbour = element("task-row-team-inbox", in: app)
        waitUntil("Beta's Team lists only its own task", in: app) {
            !title.exists && neighbour.exists && neighbour.label.contains("Beta team only") && added.count == 0
        }
    }

    /// With Team gone, Alpha's Personal is the only Inbox in All Workspaces: Beta is encrypted, so
    /// Combined Lists leave it out. The draft begun for Team stays with Team all the same. Only a
    /// fresh one opens for Personal without a question, shows that before anything is typed, and
    /// is saved there.
    @MainActor
    func testOnlyInboxLeftIsPreselectedForAFreshDraftAlone() {
        let app = XCUIApplication.launchWithFixtures(
            flags: ["--switching-fixture", "--two-workspaces", "--revocable-alpha-team", "--encrypted-beta"])
        let earlier = "Return the projector"
        let fresh = "Book the studio"
        let title = element("quick-add-title", in: app)
        let destination = app.buttons["capture-destination"].firstMatch
        let refusal = element("quick-add-error", in: app)
        let teamRow = element("combined-task-account:switch-qa-Alpha-team-inbox", in: app)

        // A draft for the default, Alpha's Team.
        guard openCombinedLists(in: app), reveal(teamRow, "Combined Lists shows Alpha's Team", in: app),
            chooseDefault("Alpha · Team", in: app), tapNewTask(in: app),
            waitUntil(
                "New Task opens Quick Add for the default", in: app,
                { title.exists && title.isEnabled && isAlphasTeam(destination) }),
            waitForFocus(on: title, in: app), let keyboardWasUp = waitForRestingKeyboard(in: app)
        else { return }
        app.typeText(earlier)
        waitForValue(earlier, of: title)

        // Team goes away. The draft doesn't move to the only Inbox left.
        revokeAlphaTeam()
        guard waitUntil("The draft stays with Team", in: app, { refusesTeam(refusal, for: destination) })
        else { return }
        waitForValue(earlier, of: title, "The text stays when the workspace goes away")
        guard waitForKeyboard(up: keyboardWasUp, in: app), discardDraft(in: app) else { return }

        // Each source in Combined Lists has one Open Workspace button.
        guard openCombinedLists(in: app) else { return }
        let sources = buttons(labelled: "Open Workspace", in: app)
        let showsOnlyPersonal = waitUntil("Combined Lists shows Alpha's Personal alone", in: app) {
            guard sources.count == 1, let name = sources.firstMatch.value as? String else { return false }
            return name.contains("Alpha") && name.contains("Personal")
        }
        guard showsOnlyPersonal else { return }
        XCTAssertFalse(teamRow.exists, "The lost workspace is not listed")

        // One tap opens Quick Add. With a choice to make, New Task would open its menu instead.
        guard tapNewTask(in: app),
            waitUntil(
                "New Task opens Quick Add for the only Inbox left", in: app,
                { title.exists && title.isEnabled && destination.isEnabled && isAlphasPersonal(destination) })
        else { return }
        XCTAssertTrue(element("quick-add-target", in: app).label.contains("Inbox"), "The Inbox is the target")
        XCTAssertFalse(refusal.exists, "The fresh draft can be saved where it opened")
        XCTAssertFalse(app.buttons["quick-add-save"].firstMatch.isEnabled, "Quick Add opens without the earlier text")

        // Typing binds the draft to the workspace shown, and Add saves it there.
        guard waitForFocus(on: title, in: app), let keyboardWasUpForFresh = waitForRestingKeyboard(in: app)
        else { return }
        app.typeText(fresh)
        waitForValue(fresh, of: title)
        let isBound = waitUntil("The typed draft belongs to Alpha's Personal", in: app) {
            destination.exists && !destination.isEnabled && isAlphasPersonal(destination) && !refusal.exists
        }
        guard isBound, waitForKeyboard(up: keyboardWasUpForFresh, in: app), tapAdd(in: app),
            waitUntil(
                "Quick Add closes (\(saveState(in: app, expectedTitle: fresh)))",
                in: app, { !title.exists })
        else { return }
        selectTab("Inbox", in: app)
        waitUntil("Alpha's Inbox lists only the fresh task, once", in: app) {
            rows("task-row-", titled: fresh, in: app).count == 1
                && rows("task-row-", titled: earlier, in: app).count == 0
        }
    }

    // MARK: Helpers

    @MainActor
    private func waitForFocus(
        on title: XCUIElement, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        waitUntil("The title has the keyboard focus", in: app, file: file, line: line) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
    }

    /// Waits, before typing, until the keyboard and the sheet rest.
    /// - Returns: Whether the keyboard is on screen, for ``waitForKeyboard(up:in:)``, or `nil`
    ///   after a failure.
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

    /// Waits, before the first tap after typing, until the keyboard is where it was before.
    ///
    /// XCUITest types on a virtual hardware keyboard. On some Macs iOS puts the keyboard on
    /// screen away for it before the first letter and brings it back 1.4 s later. The sheet
    /// moves down and up with it. A tap just then does nothing, because its button has moved
    /// away before the finger lifts, or it hits the keyboard's Return key, which saves like Add.
    ///
    /// With a hardware keyboard connected, a simulator can keep the keyboard minimized all the
    /// time, and the sheet stays put. After typing, XCUITest reports the same frame below the
    /// screen in both cases. Only the state before typing tells whether a keyboard is to come.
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

    /// Alpha no longer lists Team, nor its task. Quick Add stays open.
    @MainActor
    private func revokeAlphaTeam() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.revokeTeamNotification as CFString), nil, nil, true)
    }

    @MainActor
    private func isAlphasTeam(_ destination: XCUIElement) -> Bool {
        destination.exists && destination.label.contains("Alpha") && destination.label.contains("Team")
    }

    @MainActor
    private func isAlphasPersonal(_ destination: XCUIElement) -> Bool {
        destination.exists && destination.label.contains("Alpha") && destination.label.contains("Personal")
    }

    /// The draft is refused, and still for Alpha's Team.
    @MainActor
    private func refusesTeam(_ refusal: XCUIElement, for destination: XCUIElement) -> Bool {
        refusal.exists && refusal.label.contains("Workspace no longer available") && isAlphasTeam(destination)
    }

    /// Opens Combined Lists and returns once both servers have answered: `alphaRow` is Alpha's,
    /// and Beta's Team comes last. New Task doesn't offer a server that is still loading.
    @MainActor
    private func openCombinedLists(showing alphaRow: XCUIElement, in app: XCUIApplication) -> Bool {
        let betaRow = element("combined-task-account:switch-qa-Beta-team-inbox", in: app)
        return openCombinedLists(in: app) && reveal(alphaRow, "Combined Lists shows Alpha's task", in: app)
            && reveal(betaRow, "Combined Lists shows Beta's Team", in: app)
    }

    /// Scrolls down for a row that isn't there after two seconds: the list builds rows lazily.
    @MainActor
    private func reveal(_ row: XCUIElement, _ what: String, in app: XCUIApplication) -> Bool {
        waitUntil(what, in: app) {
            if row.waitForPresence(timeout: 2) { return true }
            app.swipeUp(velocity: .slow)
            return row.exists
        }
    }

    /// Chooses `name` in New Task › Default for New Tasks. New Task's own menu, which can stay
    /// in sight above the submenu, has a row of the same name that opens Quick Add at once. Only
    /// a row below Ask Every Time sets the default.
    @MainActor
    private func chooseDefault(_ name: String, in app: XCUIApplication) -> Bool {
        guard tapNewTask(in: app) else { return false }
        let submenu = buttons(labelled: "Default for New Tasks", in: app).firstMatch
        guard waitForStableControl(submenu, "New Task offers a default", in: app) else { return false }
        submenu.tap()
        let ask = buttons(labelled: "Ask Every Time", in: app).firstMatch
        guard waitForStableControl(ask, "The submenu opens", in: app) else { return false }
        var choice: XCUIElement?
        let isOffered = waitUntil("\(name) can be the default", in: app) {
            choice = buttons(labelled: name, in: app).allElementsBoundByIndex
                .first { $0.isHittable && $0.frame.minY >= ask.frame.maxY }
            return choice != nil
        }
        guard isOffered, let choice else { return false }
        choice.tap()
        let title = element("quick-add-title", in: app)
        return waitUntil("The menu closes and Combined Lists stays", in: app) {
            !ask.exists && !title.exists && newTask(in: app).exists
        }
    }

    /// The Inbox button under the refusal. The tab behind the sheet has the same name.
    @MainActor
    private func moveToInbox(below refusal: XCUIElement, in app: XCUIApplication) -> Bool {
        let target = element("quick-add-target", in: app)
        var inbox: XCUIElement?
        let isOffered = waitUntil("Quick Add offers the Inbox that is left", in: app) {
            inbox = buttons(labelled: "Inbox", in: app).allElementsBoundByIndex.first {
                $0.isHittable && $0.isEnabled && $0.frame.minY >= refusal.frame.maxY
                    && $0.frame.maxY <= target.frame.minY
            }
            return inbox != nil
        }
        guard isOffered, let inbox else { return false }
        inbox.tap()
        return true
    }

    @MainActor
    private func saveState(in app: XCUIApplication, expectedTitle: String) -> String {
        // Only evaluated on timeout. Keep the task text and destination names out of the log.
        let title = element("quick-add-title", in: app)
        let add = app.buttons["quick-add-save"].firstMatch
        let destination = app.buttons["capture-destination"].firstMatch
        let unchanged = title.exists && title.value as? String == expectedTitle
        let refused = element("quick-add-error", in: app).exists
        let personal = destination.exists && isAlphasPersonal(destination)
        let enabled = add.exists && add.isEnabled
        return "title unchanged=\(unchanged), Personal=\(personal), error=\(refused), Add enabled=\(enabled)"
    }

    @MainActor
    private func newTask(in app: XCUIApplication) -> XCUIElement {
        app.buttons["combined-add"].firstMatch
    }

    /// Opens Quick Add for the default, or a menu without one.
    @MainActor
    private func tapNewTask(in app: XCUIApplication) -> Bool {
        let add = newTask(in: app)
        guard waitForStableControl(add, "New Task can be tapped", in: app) else { return false }
        add.tap()
        return true
    }

    @MainActor
    private func tapAdd(in app: XCUIApplication) -> Bool {
        let add = app.buttons["quick-add-save"].firstMatch
        guard waitForStableControl(add, "Add can be tapped", in: app) else { return false }
        add.tap()
        return true
    }

    /// Cancels an edited draft and confirms that it is to be discarded.
    @MainActor
    private func discardDraft(in app: XCUIApplication) -> Bool {
        let cancel = app.buttons["quick-add-cancel"].firstMatch
        guard waitForStableControl(cancel, "Quick Add can be cancelled", in: app) else { return false }
        cancel.tap()
        let discard = app.buttons["Discard"].firstMatch
        guard waitForStableControl(discard, "Quick Add asks before it discards", in: app) else { return false }
        discard.tap()
        let title = element("quick-add-title", in: app)
        return waitUntil("Quick Add closes", in: app) { !title.exists }
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        guard waitForStableControl(tab, "The \(name) tab can be tapped", in: app) else { return }
        tab.tap()
    }

    /// Task rows whose identifier begins with `prefix`.
    @MainActor
    private func rows(_ prefix: String, titled title: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH %@ AND label BEGINSWITH %@", prefix, title))
    }

    /// By label alone: Open Workspace has the server and workspace as its value.
    @MainActor
    private func buttons(labelled label: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.buttons.matching(NSPredicate(format: "label == %@", label))
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
