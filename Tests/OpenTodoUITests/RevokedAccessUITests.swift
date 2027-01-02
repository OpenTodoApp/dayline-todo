import XCTest

#if os(iOS)
/// The selected server withdraws a workspace while a saved combined view of it is being edited
/// (checklist 2A).
///
/// The regular picker's sample servers, Alpha and Beta, use the same workspace, project and
/// task IDs, so a lost destination could be mistaken for one that still exists.
/// CombinedViewDraftTests and WorkspaceViewsTests cover the rules below the app.
final class RevokedAccessUITests: XCTestCase {
    /// `SwitchingFixture.revokeTeamNotification`, which this target can't import.
    private static let revokeTeamNotification = "dayline.fixture.revoke-alpha-team"

    override func setUp() {
        continueAfterFailure = false
    }

    /// The view holds Alpha's Team, and Beta's Team is being added when Alpha's goes away. One
    /// destination is left then. New Task must ask for it: the view still names two.
    @MainActor
    func testWorkspaceRevokedWhileEditingAViewNeverRedirectsANewTask() {
        let app = XCUIApplication.launchWithFixtures(
            flags: ["--switching-fixture", "--two-workspaces", "--revocable-alpha-team"])
        let alphaTask = element("combined-task-account:switch-qa-Alpha-team-inbox", in: app)
        let betaTask = element("combined-task-account:switch-qa-Beta-team-inbox", in: app)
        let alphaTeam = app.switches["combined-switch-qa-Alpha-team"].firstMatch
        let betaTeam = app.switches["combined-switch-qa-Beta-team"].firstMatch
        let save = app.buttons["combined-save"].firstMatch

        // A saved view of Alpha's Team alone.
        guard openCombinedLists(in: app) else { return }
        let create = app.buttons["combined-new"].firstMatch
        guard waitForStableControl(create, "New View can be tapped", in: app) else { return }
        create.tap()
        guard turnOn(alphaTeam, "Alpha's Team", in: app) else { return }
        let name = app.textFields["combined-name"].firstMatch
        name.tap()
        name.typeText("Weekend")
        waitForValue("Weekend", of: name)
        guard waitForStableControl(save, "The new view can be saved", in: app) else { return }
        save.tap()
        let showsAlphaOnly = waitUntil("The view lists Alpha's Team alone", in: app) {
            !save.exists && alphaTask.exists && !betaTask.exists
        }
        guard showsAlphaOnly else { return }

        // Alpha's Team goes away in the middle of an edit.
        let edit = app.buttons["Edit View"].firstMatch
        guard waitForStableControl(edit, "Edit View can be tapped", in: app) else { return }
        edit.tap()
        guard waitUntil("The editor shows the saved choice", in: app, { isOn(alphaTeam) }),
            turnOn(betaTeam, "Beta's Team", in: app)
        else { return }
        revokeAlphaTeam()
        let revoked = app.switches["Workspace no longer available"].firstMatch
        guard waitUntil("The editor says that a workspace is gone", in: app, { revoked.exists && !alphaTeam.exists })
        else { return }
        XCTAssertTrue(isOn(revoked), "The lost workspace stays chosen until the user removes it")
        XCTAssertTrue(isOn(betaTeam), "The unsaved choice is kept")
        let alphaPersonal = app.switches["combined-switch-qa-Alpha-default"].firstMatch
        XCTAssertTrue(alphaPersonal.exists, "Alpha itself is still there")
        XCTAssertFalse(isOn(alphaPersonal), "Alpha's other workspace doesn't take the place of the lost one")

        guard waitForStableControl(save, "The edited view can be saved", in: app) else { return }
        save.tap()
        let missing = app.staticTexts["Workspace no longer available"].firstMatch
        let showsBetaAndGap = waitUntil("The view lists Beta's Team and says what is missing", in: app) {
            !save.exists && betaTask.exists && missing.exists && !alphaTask.exists
        }
        guard showsBetaAndGap else { return }

        // New Task asks, and offers only what is left.
        let add = app.buttons["combined-add"].firstMatch
        guard waitForStableControl(add, "New Task can be tapped", in: app) else { return }
        add.tap()
        let title = element("quick-add-title", in: app)
        let target = button(labelled: "Beta · Team", in: app)
        guard waitUntil("New Task asks for a destination", in: app, { target.exists && target.isHittable })
        else { return }
        XCTAssertFalse(title.exists, "The only destination left is not taken for granted")
        for lost in ["Alpha · Team", "Alpha · Personal"] {
            XCTAssertFalse(button(labelled: lost, in: app).exists, "\(lost) is not offered")
        }
        target.tap()
        let destination = app.buttons["capture-destination"].firstMatch
        let isReady = waitUntil("Quick Add opens for the chosen workspace", in: app) {
            title.exists && title.isEnabled && destination.exists && destination.isEnabled
                && destination.label.contains("Beta") && destination.label.contains("Team")
        }
        guard isReady else { return }
        // The sheet can expose its controls before the keyboard has moved to the title.
        let hasFocus = waitUntil("The title has keyboard focus in the chosen workspace", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        guard hasFocus else { return }
        app.typeText("Book the studio")
        waitForValue("Book the studio", of: title)
        app.typeText("\n")

        // The task is in Beta's Team, once, and Alpha received nothing.
        let added = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH 'Book the studio'"))
        let neighbour = element("task-row-team-inbox", in: app)
        let isInBeta = waitUntil("The task is in Beta's Team once", in: app) {
            !title.exists && added.count == 1 && neighbour.exists && neighbour.label.contains("Beta team only")
        }
        guard isInBeta, openAlpha(in: app) else { return }
        selectTab("Inbox", in: app)
        let empty = app.buttons["empty-state-add-task"].firstMatch
        waitUntil("Alpha's Inbox is empty", in: app) { empty.exists && empty.isHittable && !added.firstMatch.exists }
    }

    // MARK: Helpers

    /// Alpha no longer lists Team, nor its task. The editor stays open.
    @MainActor
    private func revokeAlphaTeam() {
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.revokeTeamNotification as CFString), nil, nil, true)
    }

    /// Through its favorite, which opens only on the right server: Beta has a project of the
    /// same ID.
    @MainActor
    private func openAlpha(in app: XCUIApplication) -> Bool {
        selectTab("Projects", in: app)
        let favorite = app.buttons["server-favorite-account:switch-qa-Alpha-launch"].firstMatch
        scrollClearOfBottomBars(favorite, in: app)
        favorite.tap()
        let row = element("task-row-one", in: app)
        return waitUntil("Alpha's project is open", in: app) { row.exists && row.label.contains("Alpha only") }
    }

    @MainActor
    private func turnOn(_ row: XCUIElement, _ name: String, in app: XCUIApplication) -> Bool {
        guard waitUntil("\(name) is listed", in: app, { row.exists }) else { return false }
        XCTAssertFalse(isOn(row), "\(name) is not chosen yet")
        // SwiftUI exposes the row and its nested switch separately.
        let nested = row.switches.firstMatch
        let control = nested.exists ? nested : row
        guard waitForStableControl(control, "\(name) can be chosen", in: app) else { return false }
        control.tap()
        return waitUntil("\(name) is chosen", in: app) { isOn(row) }
    }

    @MainActor
    private func isOn(_ row: XCUIElement) -> Bool {
        row.exists && row.value as? String == "1"
    }

    @MainActor
    private func selectTab(_ name: String, in app: XCUIApplication) {
        let tab = app.tabBars.buttons[name].firstMatch
        guard waitForStableControl(tab, "The \(name) tab can be tapped", in: app) else { return }
        tab.tap()
    }

    /// By label alone: Open Workspace has the server and workspace as its value.
    @MainActor
    private func button(labelled label: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
