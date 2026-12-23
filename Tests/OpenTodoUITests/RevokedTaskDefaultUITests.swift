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
            waitForFocus(on: title, in: app)
        else { return }
        app.typeText(line)
        waitForValue(line, of: title)

        // Team goes away under the open sheet.
        revokeAlphaTeam()
        let what = "Quick Add says that Team is gone and names no other workspace"
        guard waitUntil(what, in: app, { refusesTeam(refusal, for: destination) }) else { return }
        waitForValue(line, of: title, "The text stays when the workspace goes away")

        // Add changes none of that.
        guard tapAdd(in: app), waitUntil("Add is refused", in: app, { refusesTeam(refusal, for: destination) })
        else { return }
        waitForValue(line, of: title, "The refused text is kept")

        // The moved draft keeps its IDs, so a task that Add wrote anyway could pass for the one
        // saved below. The longer text tells them apart.
        let edited = line + " and its cable"
        guard waitForFocus(on: title, in: app) else { return }
        app.typeText(" and its cable")
        waitForValue(edited, of: title, "The refused text can be edited")

        // The user moves the draft to the Inbox that is left and adds it.
        guard moveToInbox(below: refusal, in: app),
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

    // MARK: Helpers

    @MainActor
    private func waitForFocus(on title: XCUIElement, in app: XCUIApplication) -> Bool {
        waitUntil("The title has the keyboard focus", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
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

    /// The draft is refused, and still for Alpha's Team.
    @MainActor
    private func refusesTeam(_ refusal: XCUIElement, for destination: XCUIElement) -> Bool {
        refusal.exists && refusal.label.contains("Workspace no longer available") && isAlphasTeam(destination)
    }

    /// Opens Combined Lists and returns once both servers have answered: `alphaRow` is Alpha's,
    /// and Beta's Team comes last. New Task doesn't offer a server that is still loading.
    @MainActor
    private func openCombinedLists(showing alphaRow: XCUIElement, in app: XCUIApplication) -> Bool {
        selectTab("Projects", in: app)
        let lists = app.buttons["combined-lists"].firstMatch
        scrollClearOfBottomBars(lists, in: app)
        lists.tap()
        let betaRow = element("combined-task-account:switch-qa-Beta-team-inbox", in: app)
        return reveal(alphaRow, "Combined Lists shows Alpha's task", in: app)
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
