import XCTest

/// The Labs project trees (docs/multi-server-labs.md) on the two sample servers, which
/// share every project ID: Launch with the sub-project Checklist in Personal, Plan in Team.
/// The rules themselves are in `LabSidebarModelTests`; these tests check that the controls
/// are there, reach the right server and survive a relaunch.
private enum LabSamples {
    static let alpha = "account:labs-sample-Alpha"
    static let beta = "account:labs-sample-Beta"

    static func server(_ owner: String) -> String { "lab-server-\(owner)" }
    static func workspaces(_ owner: String) -> String { "lab-workspaces-\(owner)" }
    static func project(_ id: String, _ owner: String) -> String { "lab-project-\(owner)-\(id)" }
    static func star(_ id: String, _ owner: String) -> String { "lab-project-star-\(owner)-\(id)" }
    static func disclosure(_ id: String, _ owner: String) -> String { "lab-disclosure-\(owner)-\(id)" }
    static func favorite(_ id: String, _ owner: String) -> String { "lab-favorite-\(owner)-\(id)" }

    /// Labs switched on. With `resetsSidebar`, what an earlier run stored for the sample
    /// sidebar is covered for this launch: an argument wins over the stored value, and text
    /// in place of data reads as nothing stored. The app still writes to its own defaults,
    /// so a relaunch without it finds what this launch saved.
    static func defaults(resetsSidebar: Bool, restoreDraft: Bool = false) -> KeyValuePairs<String, String> {
        // A draft relaunch must not inherit another test's favorites or folded servers.
        if restoreDraft {
            return [
                "LabsAccess.revealed": "YES", "LabsAccess.multiServerEnabled": "YES",
                "OpenTodoSampleLabSidebar": "reset",
            ]
        }
        return resetsSidebar
            ? [
                "LabsAccess.revealed": "YES", "LabsAccess.multiServerEnabled": "YES",
                "OpenTodoSampleLabSidebar": "reset", "OpenTodoLabCaptureDraft": "reset",
            ]
            : [
                "LabsAccess.revealed": "YES", "LabsAccess.multiServerEnabled": "YES",
                "OpenTodoLabCaptureDraft": "reset",
            ]
    }
}

#if os(iOS)
final class LabSidebarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    private func captureSidebar(_ app: XCUIApplication, name: String) {
        let detail = XCTAttachment(screenshot: app.screenshot())
        detail.name = name
        detail.lifetime = .keepAlways
        add(detail)
    }

    /// The two projects share a name and a wire ID. At AX5 both accounts must still be
    /// distinguishable, and the editor must remain reachable below the favorites.
    @MainActor
    func testGermanServerFavoritesAtLargestTextSize() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: [
                "AppleLanguages": "(de)", "AppleLocale": "de_DE",
                "UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL",
            ],
            flags: ["--switching-fixture"])
        let projects = app.tabBars.buttons["Projekte"].firstMatch
        guard waitUntil("Projekte opens", in: app, timeout: 12, { projects.exists && projects.isHittable }) else {
            return
        }
        projects.tap()
        let picker = app.buttons["server-switcher"].firstMatch
        guard waitUntil("Alpha is selected", in: app, { picker.exists && picker.label.contains("Alpha") }) else {
            return
        }
        captureSidebar(app, name: "Server favorites at AX5")
        for name in ["Alpha", "Beta"] {
            let pin = app.buttons["server-favorite-account:switch-qa-\(name)-launch"].firstMatch
            scrollClearOfBottomBars(pin, in: app)
            guard waitUntil("Favorite for \(name) is reachable", in: app, { pin.exists && pin.isHittable }) else {
                return
            }
            XCTAssertTrue(pin.label.contains("Launch"))
            XCTAssertTrue(pin.label.contains(name))
        }
        let edit = app.buttons["sidebar-edit"].firstMatch
        scrollClearOfBottomBars(edit, in: app)
        guard waitUntil("The editor is reachable", in: app, { edit.exists && edit.isHittable }) else { return }
        edit.tap()
        let done = app.buttons["sidebar-editor-done"].firstMatch
        guard waitUntil("The editor can be closed", in: app, { done.exists && done.isHittable }) else { return }
        captureSidebar(app, name: "Sidebar editor at AX5")
        done.tap()
    }

    /// The regular picker, outside Labs. Both servers use the same project and task IDs.
    @MainActor
    func testServerFavoriteOpensOnlyItsOwnProject() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let beta = app.buttons["server-favorite-account:switch-qa-Beta-launch"].firstMatch
        XCTAssertTrue(beta.waitForPresence(timeout: 6))
        captureSidebar(app, name: "Server favorites")
        beta.tap()
        let row = app.descendants(matching: .any)["task-row-one"].firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        XCTAssertTrue(row.label.contains("Beta only"))
        XCTAssertFalse(row.label.contains("Alpha only"))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let alpha = app.buttons["server-favorite-account:switch-qa-Alpha-launch"].firstMatch
        XCTAssertTrue(alpha.waitForPresence(timeout: 6))
        alpha.tap()
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        XCTAssertTrue(row.label.contains("Alpha only"))
        XCTAssertFalse(row.label.contains("Beta only"))
    }

    @MainActor
    func testEmptyServerKeepsTheOtherServersFavoriteReachable() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--empty-alpha"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let picker = app.buttons["server-switcher"].firstMatch
        guard waitUntil("Alpha is selected", in: app, { picker.exists && picker.label.contains("Alpha") }) else {
            return
        }
        let beta = app.buttons["server-favorite-account:switch-qa-Beta-launch"].firstMatch
        guard waitUntil("Beta's favorite is reachable", in: app, { beta.exists && beta.isHittable }) else { return }
        XCTAssertFalse(app.buttons["server-favorite-account:switch-qa-Alpha-launch"].firstMatch.exists)
        beta.tap()
        let row = app.descendants(matching: .any)["task-row-one"].firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        XCTAssertTrue(row.label.contains("Beta only"))
    }

    @MainActor
    func testCombinedListsIdentifyServersAtLargestTextSize() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: [
                "AppleLanguages": "(de)", "AppleLocale": "de_DE",
                "UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL",
            ],
            flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projekte"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let button = app.buttons["combined-lists"].firstMatch
        scrollClearOfBottomBars(button, in: app)
        button.tap()
        XCTAssertTrue(app.buttons["combined-new"].firstMatch.waitForPresence(timeout: 8))
        XCTAssertTrue(app.navigationBars["Listen"].firstMatch.waitForPresence(timeout: 6))
        for server in ["Alpha", "Beta"] {
            let id = "combined-task-account:switch-qa-\(server)-team-inbox"
            let row = app.descendants(matching: .any)[id].firstMatch
            // The sheet has its own search field. Scroll it in short steps without
            // using the Quick Add bar of the Projects tab behind it as the boundary.
            for _ in 0..<8 {
                if row.exists, row.isHittable, row.frame.maxY <= app.searchFields.firstMatch.frame.minY { break }
                app.swipeUp(velocity: .slow)
            }
            guard waitUntil("The task from \(server) is visible", in: app, { row.exists && row.isHittable }) else {
                return
            }
            XCTAssertTrue(row.label.contains("\(server) team only"))
            XCTAssertTrue(row.label.contains("Team"))
            captureSidebar(app, name: "Combined German \(server) AX5")
        }
    }

    @MainActor
    func testCombinedArabicKeepsMixedDirectionTaskAndServerTogether() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: ["AppleLanguages": "(ar)", "AppleLocale": "ar_SA"],
            flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["المشاريع"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let button = app.buttons["combined-lists"].firstMatch
        XCTAssertTrue(button.waitForPresence(timeout: 8))
        button.tap()
        XCTAssertTrue(app.navigationBars["القوائم المجمّعة"].firstMatch.waitForPresence(timeout: 8))
        let beta = app.buttons["combined-task-account:switch-qa-Beta-team-inbox"].firstMatch
        for _ in 0..<4 where !beta.exists || !beta.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(beta.waitForPresence(timeout: 8))
        XCTAssertTrue(beta.label.contains("Beta team only"))
        XCTAssertTrue(beta.label.contains("Team"))
        captureSidebar(app, name: "Combined Arabic")
        beta.tap()
        let title = app.descendants(matching: .any)["task-title-field"].firstMatch
        XCTAssertTrue(title.waitForPresence(timeout: 10))
        XCTAssertEqual(title.value as? String, "Beta team only")
    }

    @MainActor
    func testCombinedResultOpensOnlyItsOwnTask() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let button = app.buttons["combined-lists"].firstMatch
        XCTAssertTrue(button.waitForPresence(timeout: 8))
        button.tap()
        let beta = app.buttons["combined-task-account:switch-qa-Beta-team-inbox"].firstMatch
        XCTAssertTrue(app.buttons["combined-new"].firstMatch.waitForPresence(timeout: 8))
        if !beta.exists || !beta.isHittable { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(beta.waitForPresence(timeout: 8))
        beta.tap()
        let field = app.descendants(matching: .any)["task-title-field"].firstMatch
        XCTAssertTrue(field.waitForPresence(timeout: 10))
        XCTAssertEqual(field.value as? String, "Beta team only")
        captureSidebar(app, name: "Beta task from combined lists")
    }

    @MainActor
    func testCombinedCaptureRequiresDestinationAndSavesOnBeta() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let button = app.buttons["combined-lists"].firstMatch
        XCTAssertTrue(button.waitForPresence(timeout: 8))
        button.tap()
        let add = app.buttons["combined-add"].firstMatch
        guard waitUntil("A destination is available", in: app, { add.exists && add.isEnabled }) else { return }
        add.tap()
        let editor = app.descendants(matching: .any)["quick-add-title"].firstMatch
        let destination = app.buttons["Beta · Team"].firstMatch
        XCTAssertTrue(destination.waitForPresence(timeout: 6))
        XCTAssertFalse(editor.exists)
        captureSidebar(app, name: "Choose capture destination")
        destination.tap()
        XCTAssertTrue(editor.waitForPresence(timeout: 10))
        let picker = app.buttons["capture-destination"].firstMatch
        XCTAssertTrue(picker.waitForPresence(timeout: 6))
        XCTAssertTrue(picker.label.contains("Beta"))
        XCTAssertTrue(picker.label.contains("Team"))
        captureSidebar(app, name: "Beta Team Quick Add")
        waitUntil("The new account is ready for input", in: app) { editor.isEnabled && picker.isEnabled }
        app.typeText("Book the studio")
        waitUntil("A typed draft cannot change servers", in: app) { picker.exists && !picker.isEnabled }
        XCTAssertTrue(picker.label.contains("Beta"))
        XCTAssertTrue(picker.label.contains("Team"))
        app.typeText("\n")
        let rows = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", "Book the studio"))
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 8))
        XCTAssertEqual(rows.count, 1)
        let team = app.descendants(matching: .any)["task-row-team-inbox"].firstMatch
        XCTAssertTrue(team.label.contains("Beta team only"))
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 8))
        let undo = app.buttons["undo-button"].firstMatch
        XCTAssertTrue(undo.waitForPresence(timeout: 5))
        undo.tap()
        XCTAssertTrue(row.waitForPresence(timeout: 8))
        XCTAssertEqual(rows.count, 1)
    }

    @MainActor
    func testCombinedDatesFollowTheOriginatingList() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--combined-dates"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let open = app.buttons["combined-lists"].firstMatch
        scrollClearOfBottomBars(open, in: app)
        open.tap()
        let elements = app.descendants(matching: .any)
        let picker = elements["combined-list"].firstMatch
        for (list, first) in [("Today", "late"), ("Upcoming", "deadline")] {
            for _ in 0..<4 where !picker.exists || !picker.isHittable { app.swipeDown(velocity: .slow) }
            XCTAssertTrue(picker.waitForPresence(timeout: 8))
            picker.tap()
            let choice = app.buttons[list].firstMatch
            XCTAssertTrue(choice.waitForPresence(timeout: 5))
            choice.tap()
            let heading = elements["combined-heading-account:switch-qa-Alpha-\(first)"].firstMatch
            let row = elements["combined-task-account:switch-qa-Alpha-\(first)"].firstMatch
            for _ in 0..<5 {
                if row.waitForExistence(timeout: 1), row.isHittable,
                    row.frame.maxY <= app.searchFields.firstMatch.frame.minY
                {
                    break
                }
                app.swipeUp(velocity: .slow)
            }
            XCTAssertTrue(heading.waitForPresence(timeout: 8))
            if list == "Today" { XCTAssertTrue(heading.label.contains("Overdue")) }
            XCTAssertTrue(row.waitForPresence(timeout: 6))
            XCTAssertFalse(heading.label.isEmpty)
            XCTAssertLessThan(heading.frame.midY, row.frame.midY)
            captureSidebar(app, name: "Combined \(list)")
        }
    }

    @MainActor
    func testCombinedListAccessibility() throws {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let open = app.buttons["combined-lists"].firstMatch
        scrollClearOfBottomBars(open, in: app)
        open.tap()
        let row = app.buttons["combined-task-account:switch-qa-Alpha-team-inbox"].firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 8))
        captureSidebar(app, name: "Combined list controls")
        try audit(app, "Combined Lists", for: [.sufficientElementDescription, .dynamicType, .textClipped])
        try audit(app, "Combined Lists", for: [.contrast, .hitRegion], outcome: .reported)
    }

    /// Both accounts have a task with the same wire ID. Refreshing from the toolbar
    /// and reactivating the scene must keep the reader at the second account.
    @MainActor
    func testCombinedRefreshKeepsPositionAndSearch() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces", "--long-inbox"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let open = app.buttons["combined-lists"].firstMatch
        scrollClearOfBottomBars(open, in: app)
        open.tap()
        let beta = app.buttons["combined-task-account:switch-qa-Beta-team-inbox"].firstMatch
        let alpha = app.buttons["combined-task-account:switch-qa-Alpha-team-inbox"].firstMatch
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForPresence(timeout: 8))
        for _ in 0..<12 {
            if beta.exists, beta.isHittable, beta.frame.maxY <= search.frame.minY { break }
            app.swipeUp()
        }
        XCTAssertTrue(beta.isHittable)
        XCTAssertTrue(beta.label.contains("Beta team only"))
        let before = beta.frame.midY
        app.buttons["Refresh"].firstMatch.tap()
        XCTAssertTrue(beta.isHittable)
        XCTAssertEqual(beta.frame.midY, before, accuracy: 3)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(beta.isHittable)
        XCTAssertEqual(beta.frame.midY, before, accuracy: 3)

        search.tap()
        // A trailing space is trimmed by the query. Use two distinct query
        // changes and check the field after each key before inspecting the rows.
        search.typeText("Beta team99")
        guard waitForValue("Beta team99", of: search) else { return }
        XCTAssertTrue(app.staticTexts["No matching tasks"].firstMatch.waitForPresence(timeout: 8))
        for expected in ["Beta team9", "Beta team"] {
            search.typeText(XCUIKeyboardKey.delete.rawValue)
            guard waitForValue(expected, of: search) else { return }
        }
        // A new search can scroll to the top. On iPhone the fourth workspace
        // then shows a count of one, but its lazy row is below the search bar
        // and absent from the accessibility tree. Scroll inside the list.
        for _ in 0..<3 {
            if beta.exists, beta.isHittable { break }
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.22))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        guard waitUntil("Only Beta matches", in: app, { beta.exists && !alpha.exists }) else { return }
        // The system hides toolbar items during search. Reactivation refreshes the same list.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertEqual(search.value as? String, "Beta team")
        XCTAssertTrue((search.value(forKey: "hasKeyboardFocus") as? Bool) == true)
        search.typeText(" only")
        guard waitForValue("Beta team only", of: search) else { return }
        XCTAssertTrue(beta.waitForPresence(timeout: 6))
        XCTAssertFalse(alpha.exists)
    }

    @MainActor
    func testCombinedRegularListsKeepSearchInSavedWorkspace() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let button = app.buttons["combined-lists"].firstMatch
        XCTAssertTrue(button.waitForPresence(timeout: 8))
        button.tap()
        let rows = app.descendants(matching: .any)
        let alpha = rows["combined-task-account:switch-qa-Alpha-team-inbox"].firstMatch
        let beta = rows["combined-task-account:switch-qa-Beta-team-inbox"].firstMatch
        XCTAssertTrue(alpha.waitForPresence(timeout: 8))
        XCTAssertTrue(alpha.label.contains("Alpha team only"))
        captureSidebar(app, name: "Combined workspaces")
        let create = app.buttons["combined-new"].firstMatch
        let needsScroll = !beta.exists
        if needsScroll { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(beta.waitForPresence(timeout: 8))
        XCTAssertTrue(beta.label.contains("Beta team only"))
        if needsScroll { beta.swipeDown(velocity: .slow) }
        create.tap()
        let choice = app.switches["combined-switch-qa-Beta-team"].firstMatch
        XCTAssertTrue(choice.waitForPresence(timeout: 6))
        let control = choice.switches.firstMatch
        (control.exists ? control : choice).tap()
        let name = app.textFields["combined-name"].firstMatch
        name.tap()
        name.typeText("Weekend")
        let save = app.buttons["combined-save"].firstMatch
        guard waitUntil("A name and a workspace enable Save", in: app, { save.isEnabled }) else { return }
        save.tap()
        guard waitUntil("Only Beta is selected", in: app, { beta.exists && !alpha.exists }) else { return }
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForPresence(timeout: 6))
        search.tap()
        search.typeText("only")
        XCTAssertTrue(beta.waitForPresence(timeout: 6))
        XCTAssertFalse(alpha.exists)
        search.typeText(" missing")
        XCTAssertTrue(app.staticTexts["No matching tasks"].firstMatch.waitForPresence(timeout: 6))
        XCTAssertFalse(beta.exists)
    }

    /// The first drag proves that the gesture closes the editor while nothing was typed.
    @MainActor
    func testCombinedViewDraftSurvivesASwipe() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        XCTAssertTrue(projects.waitForPresence(timeout: 12))
        projects.tap()
        let button = app.buttons["combined-lists"].firstMatch
        XCTAssertTrue(button.waitForPresence(timeout: 8))
        button.tap()
        let create = app.buttons["combined-new"].firstMatch
        let bar = app.navigationBars["Choose workspaces"].firstMatch
        let name = app.textFields["combined-name"].firstMatch
        func openEditor() -> Bool {
            guard waitUntil("New View is reachable", in: app, { create.exists && create.isHittable }) else {
                return false
            }
            create.tap()
            return waitUntil("The editor is open", in: app) { bar.exists && name.exists && name.isHittable }
        }
        func dragDown() {
            let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: app.frame.height * 0.7))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        }
        guard openEditor() else { return }
        dragDown()
        guard waitUntil("An untouched editor closes", in: app, { !bar.exists }) else { return }

        guard openEditor() else { return }
        name.tap()
        name.typeText("Weekend")
        dragDown()
        guard waitUntil("The sheet is back in place", in: app, { bar.exists && name.isHittable }) else { return }
        XCTAssertEqual(name.value as? String, "Weekend")
        captureSidebar(app, name: "Edited view after a swipe")
        bar.buttons["Cancel"].firstMatch.tap()
        guard waitUntil("Cancel still closes the editor", in: app, { !bar.exists }) else { return }
        XCTAssertTrue(create.exists)
    }

    @MainActor
    func testChooseInactiveWorkspaceOpensOnlyItsInbox() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        let picker = app.buttons["server-switcher"].firstMatch
        func openPicker(on name: String) {
            XCTAssertTrue(projects.waitForPresence(timeout: 12))
            projects.tap()
            guard waitUntil("Picker shows \(name)", in: app, { picker.isHittable && picker.label.contains(name) })
            else { return }
            picker.tap()
        }
        func chooseTeam(on server: String) {
            // iOS drops the identifiers of menu actions with subtitles. Both Team
            // rows have the same title and counts. Check the inactive section too.
            let header = app.staticTexts["\(server) · Last known counts"].firstMatch
            XCTAssertTrue(header.waitForPresence(timeout: 6))
            let teams = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Team, 1 in Inbox"))
            XCTAssertEqual(teams.count, 2)
            let target = teams.element(boundBy: 1)
            XCTAssertGreaterThan(target.frame.midY, header.frame.maxY)
            target.tap()
        }
        openPicker(on: "Alpha")
        let beta = app.descendants(matching: .any)["server-choice-switch-qa-Beta"].firstMatch
        XCTAssertTrue(beta.waitForPresence(timeout: 6))
        beta.tap()
        openPicker(on: "Beta")
        captureSidebar(app, name: "Workspace counts by server")
        chooseTeam(on: "Alpha")
        let row = app.descendants(matching: .any)["task-row-team-inbox"].firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        XCTAssertTrue(row.label.contains("Alpha team only"))
        openPicker(on: "Alpha")
        chooseTeam(on: "Beta")
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        XCTAssertTrue(row.label.contains("Beta team only"))
    }

    @MainActor
    func testGermanWorkspaceCountsAtLargestTextSize() {
        let app = XCUIApplication.launchWithFixtures(
            defaults: [
                "AppleLanguages": "(de)", "AppleLocale": "de_DE",
                "UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL",
            ],
            flags: ["--switching-fixture", "--two-workspaces"])
        let projects = app.tabBars.buttons["Projekte"].firstMatch
        let picker = app.buttons["server-switcher"].firstMatch
        for name in ["Alpha", "Beta"] {
            XCTAssertTrue(projects.waitForPresence(timeout: 12))
            projects.tap()
            guard waitUntil("Picker shows \(name)", in: app, { picker.isHittable && picker.label.contains(name) })
            else { return }
            picker.tap()
            if name == "Alpha" {
                let beta = app.descendants(matching: .any)["server-choice-switch-qa-Beta"].firstMatch
                XCTAssertTrue(beta.waitForPresence(timeout: 6))
                beta.tap()
            }
        }
        let header = app.staticTexts["Alpha · Zuletzt bekannte Anzahl"].firstMatch
        XCTAssertTrue(header.waitForPresence(timeout: 6))
        func button(_ prefix: String) -> XCUIElement {
            app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix)).firstMatch
        }
        let target = button("Alpha · Team")
        XCTAssertTrue(button("Beta · Team").waitForPresence(timeout: 6))
        for _ in 0..<4 {
            if target.isHittable { break }
            let rows = [button("Alpha · Persönlich"), button("Beta · Team"), button("Beta · Persönlich")]
            guard let visible = rows.first(where: { $0.isHittable }) else { break }
            visible.swipeUp()
        }
        guard waitUntil("Alpha's Team is reachable", in: app, { target.isHittable }) else { return }
        XCTAssertTrue(target.label.contains("1 im Eingang"))
        XCTAssertTrue(target.label.contains("Zuletzt bekannte Anzahl"))
        captureSidebar(app, name: "German counts by server at AX5")
        target.tap()
        let row = app.descendants(matching: .any)["task-row-team-inbox"].firstMatch
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        XCTAssertTrue(row.label.contains("Alpha team only"))
    }

    @MainActor
    func testRegularSidebarCanHideAndRestoreFiltersAcrossServers() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--switching-fixture"])
        let projects = app.tabBars.buttons["Projects"].firstMatch
        guard waitUntil("Projects is reachable", in: app, timeout: 12, { projects.exists }) else { return }
        projects.tap()
        let edit = app.buttons["sidebar-edit"].firstMatch
        let filters = app.descendants(matching: .any)["projects-filters"].firstMatch
        let picker = app.buttons["server-switcher"].firstMatch
        guard waitUntil("Alpha shows filters and Edit Sidebar", in: app, {
            picker.exists && picker.label.contains("Alpha") && filters.exists && edit.exists
        }) else { return }

        func toggleFilters() {
            edit.tap()
            let toggle = app.switches["sidebar-editor-row-filters"].firstMatch
            guard waitUntil("The Filters switch appears", in: app, { toggle.exists }) else { return }
            let control = toggle.switches.firstMatch
            (control.exists ? control : toggle).tap()
            let done = app.buttons["sidebar-editor-done"].firstMatch
            done.tap()
            waitUntil("The editor is dismissed", in: app) { !done.exists && !toggle.exists }
        }
        toggleFilters()
        guard waitUntil("Filters is hidden, the picker stays", in: app, {
            picker.isHittable && !filters.exists
        }) else { return }
        picker.tap()
        let beta = app.descendants(matching: .any)["server-choice-switch-qa-Beta"].firstMatch
        guard waitUntil("Beta can be chosen", in: app, { beta.exists }) else { return }
        beta.tap()
        guard waitUntil("Beta's shell is ready", in: app, { projects.exists && projects.isHittable }) else { return }
        projects.tap()
        guard waitUntil("Beta still hides filters", in: app, {
            picker.exists && picker.label.contains("Beta") && edit.isHittable && !filters.exists
        }) else { return }
        toggleFilters()
        waitUntil("Filters is visible again", in: app) { filters.exists && picker.isHittable }
    }

    @MainActor
    func testFavoritesAndFoldingSurviveRelaunch() {
        let launch = LabSamples.project("shared", LabSamples.alpha)
        let checklist = LabSamples.project("checklist", LabSamples.alpha)
        let plan = LabSamples.project("planning", LabSamples.alpha)
        let favorite = LabSamples.favorite("shared", LabSamples.alpha)
        let disclosure = LabSamples.disclosure("shared", LabSamples.alpha)
        let alpha = LabSamples.server(LabSamples.alpha)

        let app = openSamples(resetsSidebar: true)
        waitForScreen("Alpha's tree is unfolded, without favorites", in: app) { screen in
            screen[launch] != nil && screen[checklist] != nil && screen[plan] != nil && screen[favorite] == nil
        }

        tap(LabSamples.star("shared", LabSamples.alpha), in: app)
        waitForScreen("The favorite is above the servers and still in Alpha's tree", in: app) { screen in
            guard let shortcut = screen[favorite], let server = screen[alpha], let row = screen[launch] else {
                return false
            }
            return shortcut.frame.maxY <= server.frame.minY && server.frame.minY < row.frame.minY
                && screen[LabSamples.favorite("shared", LabSamples.beta)] == nil
        }

        tap(disclosure, in: app)
        waitForScreen("Folding Launch hides its sub-project only", in: app) { screen in
            screen[launch] != nil && screen[plan] != nil && screen[checklist] == nil
        }
        tap(alpha, in: app)
        waitForScreen("Folding Alpha keeps its favorite and leaves Beta unfolded", in: app) { screen in
            screen[alpha]?.value as? String == "Collapsed" && screen[favorite] != nil
                && screen[launch] == nil && screen[plan] == nil
                && screen[LabSamples.project("checklist", LabSamples.beta)] != nil
        }

        app.terminate()
        let relaunched = openSamples(resetsSidebar: false)
        waitForScreen("The favorite and the folded server are still there", in: relaunched) { screen in
            screen[alpha]?.value as? String == "Collapsed" && screen[favorite] != nil && screen[launch] == nil
        }
        tap(alpha, in: relaunched)
        waitForScreen("Launch is still folded", in: relaunched) { screen in
            screen[launch] != nil && screen[disclosure]?.value as? String == "Collapsed" && screen[checklist] == nil
        }
        tap(favorite, in: relaunched)
        waitUntil("The favorite opens Alpha's Launch, not Beta's", in: relaunched) {
            relaunched.staticTexts["Alpha · Launch"].firstMatch.exists
                && !relaunched.staticTexts["Beta · Launch"].firstMatch.exists
        }
    }

    @MainActor
    func testWorkspaceFilterLeavesTodayAndInboxAlone() {
        let launch = LabSamples.project("shared", LabSamples.alpha)
        let checklist = LabSamples.project("checklist", LabSamples.alpha)
        let plan = LabSamples.project("planning", LabSamples.alpha)
        let filter = LabSamples.workspaces(LabSamples.alpha)

        let app = openSamples(resetsSidebar: true)
        waitForScreen("Both of Alpha's workspaces show", in: app) { screen in
            screen[filter] != nil && screen[launch] != nil && screen[checklist] != nil && screen[plan] != nil
        }
        switchWorkspace("Personal", filter: filter, in: app)
        waitForScreen("Only Alpha's Team is left, Beta keeps both", in: app) { screen in
            screen[plan] != nil && screen[launch] == nil && screen[checklist] == nil
                && screen[LabSamples.project("shared", LabSamples.beta)] != nil
        }

        tap("labs-today", in: app)
        waitUntil("Today still shows Alpha's Personal, and not its Team", in: app) {
            app.staticTexts["Alpha · Launch"].firstMatch.exists && app.staticTexts["Beta · Launch"].firstMatch.exists
                && !app.staticTexts["Alpha · Plan"].firstMatch.exists
        }
        goBack(in: app)
        tap("labs-inbox", in: app)
        waitUntil("The Inbox still shows both servers", in: app) {
            app.staticTexts["Alpha · Inbox"].firstMatch.exists && app.staticTexts["Beta · Inbox"].firstMatch.exists
        }
        goBack(in: app)

        switchWorkspace("Personal", filter: filter, in: app)
        waitForScreen("Alpha shows both workspaces again", in: app) { screen in
            screen[launch] != nil && screen[checklist] != nil && screen[plan] != nil
        }

        tap(launch, in: app)
        waitUntil("Alpha's Launch opens", in: app) { app.staticTexts["Alpha · Launch"].firstMatch.exists }
        tap("labs-server-picker", in: app)
        let betaTeam = app.buttons.matching(
            NSPredicate(
                format: "identifier == %@ OR (label CONTAINS %@ AND label CONTAINS %@)",
                "labs-choice-\(LabSamples.beta)-team", "beta.example.test", "Team")
        ).firstMatch
        waitUntil("Beta's Team is available from the project", in: app) { betaTeam.exists && betaTeam.isHittable }
        betaTeam.tap()
        waitUntil("Switching closes the project", in: app) {
            app.buttons["labs-today"].firstMatch.exists && !app.staticTexts["Alpha · Launch"].firstMatch.exists
        }
        tap("labs-today", in: app)
        waitUntil("Only Beta switched to Team", in: app) {
            app.staticTexts["Alpha · Launch"].firstMatch.exists && app.staticTexts["Beta · Plan"].firstMatch.exists
                && !app.staticTexts["Beta · Launch"].firstMatch.exists
        }
    }

    @MainActor
    func testCombinedCompletionAndCaptureStayWithTheirServer() {
        let app = openSamples(resetsSidebar: true)
        tap("labs-today", in: app)
        let alpha = app.staticTexts["Alpha · Launch"].firstMatch
        let beta = app.staticTexts["Beta · Launch"].firstMatch
        waitUntil("Both servers have a task with the same ID", in: app) { alpha.exists && beta.exists }
        tap("labs-complete-\(LabSamples.alpha)-one", in: app)
        waitUntil("Only Alpha changed", in: app) { !alpha.exists && beta.exists }
        tap("labs-undo", in: app)
        waitUntil("Alpha is back and Beta stayed visible", in: app) { alpha.exists && beta.exists }
        goBack(in: app)
        tap(LabSamples.project("shared", LabSamples.beta), in: app)
        tap("labs-add-task", in: app)
        let field = app.textFields["labs-task-title"].firstMatch
        waitUntil("Capture opens", in: app) { field.isHittable }
        field.tap()
        field.typeText("Only Beta")
        tap("labs-task-save", in: app)
        let added = app.staticTexts["Only Beta"].firstMatch
        waitUntil("The new task is in Beta's project", in: app) { added.exists && beta.exists }
        goBack(in: app)
        tap(LabSamples.project("shared", LabSamples.alpha), in: app)
        waitUntil("The matching project on Alpha is unchanged", in: app) { alpha.exists && !added.exists }
    }

    @MainActor
    func testRenameUndoFollowsOriginalServerAfterSwitch() {
        let app = openSamples(resetsSidebar: true)
        tap("labs-today", in: app)
        tap("labs-rename-\(LabSamples.beta)-one", in: app)
        let field = app.textFields["labs-task-title"].firstMatch
        waitUntil("Editing the Beta title", in: app) { field.isHittable && field.value as? String == "Beta · Launch" }
        field.tap()
        field.typeText(" revised")
        tap("labs-task-save", in: app)
        let changed = app.staticTexts["Beta · Launch revised"].firstMatch
        let alpha = app.staticTexts["Alpha · Launch"].firstMatch
        waitUntil("Only Beta was renamed", in: app) { changed.exists && alpha.exists }
        goBack(in: app)
        tap(LabSamples.project("shared", LabSamples.alpha), in: app)
        tap("labs-undo", in: app)
        waitUntil("Alpha kept its title", in: app) { alpha.exists && !app.buttons["labs-undo"].firstMatch.exists }
        goBack(in: app)
        tap("labs-today", in: app)
        waitUntil("Beta was restored", in: app) {
            app.staticTexts["Beta · Launch"].firstMatch.exists && alpha.exists && !changed.exists
        }
    }

    @MainActor
    func testProjectDraftKeepsDestinationThroughRelaunch() {
        let app = openSamples(resetsSidebar: true)
        tap(LabSamples.project("shared", LabSamples.beta), in: app)
        tap("labs-add-task", in: app)
        let field = app.textFields["labs-task-title"].firstMatch
        waitUntil("The new task opens", in: app) { field.isHittable }
        field.tap()
        field.typeText("Beta draft")
        tap("labs-editor-close", in: app)
        waitUntil("The draft is resumable", in: app) { app.buttons["labs-resume"].firstMatch.exists }
        app.terminate()

        let again = openSamples(resetsSidebar: true, restoreDraft: true)
        tap(LabSamples.project("shared", LabSamples.alpha), in: again)
        tap("labs-resume", in: again)
        waitUntil("Beta text survives the restart", in: again) {
            again.textFields["labs-task-title"].firstMatch.value as? String == "Beta draft"
        }
        tap("labs-task-save", in: again)
        let added = again.staticTexts["Beta draft"].firstMatch
        waitUntil("The draft is cleared without writing on Alpha", in: again) {
            !again.buttons["labs-resume"].firstMatch.exists
                && again.staticTexts["Alpha · Launch"].firstMatch.exists && !added.exists
        }
        goBack(in: again)
        let beta = again.buttons[LabSamples.server(LabSamples.beta)].firstMatch
        waitUntil("Back on the sample servers", in: again) { beta.exists }
        if !again.buttons[LabSamples.project("shared", LabSamples.beta)].firstMatch.exists {
            again.buttons[LabSamples.server(LabSamples.alpha)].firstMatch.swipeUp()
        }
        tap(LabSamples.project("shared", LabSamples.beta), in: again)
        waitUntil("Beta has the only copy", in: again) {
            again.staticTexts["Beta · Launch"].firstMatch.exists && added.exists
                && again.staticTexts.matching(NSPredicate(format: "label == %@", "Beta draft")).count == 1
        }
    }

    @MainActor
    func testCombinedWorkspaceSelectionAlsoFiltersSearch() {
        let app = openSamples(resetsSidebar: true)
        tap("labs-today", in: app)
        tap("labs-list-scope", in: app)
        tap("All Workspaces", in: app)
        let alpha = app.staticTexts["Alpha · Plan"].firstMatch
        let beta = app.staticTexts["Beta · Plan"].firstMatch
        waitUntil("Team tasks appear on both servers", in: app) { alpha.exists && beta.exists }
        tap("labs-list-scope", in: app)
        tap("New Workspace View…", in: app)
        let name = app.textFields["labs-view-name"].firstMatch
        waitUntil("Name the view", in: app) { name.isHittable }
        name.tap()
        name.typeText("Beta Team")
        let choice = app.switches["labs-member-\(LabSamples.beta)-team"].firstMatch
        waitUntil("Choose Beta's Team", in: app) { choice.isHittable }
        let control = choice.switches.firstMatch
        (control.exists ? control : choice).tap()
        tap("labs-view-save", in: app)
        waitUntil("Only Beta's Team remains", in: app) { !alpha.exists && beta.exists }
        goBack(in: app)
        tap("labs-more-lists", in: app)
        // The Search tab beneath the Labs sheet has the same label.
        let searches = app.buttons.matching(NSPredicate(format: "label == %@", "Search"))
        var search: XCUIElement?
        waitUntil("Search is available in More Lists", in: app) {
            search = searches.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
            return search != nil
        }
        search?.tap()
        let query = app.textFields["labs-query"].firstMatch
        waitUntil("Search opens", in: app) { query.isHittable }
        query.tap()
        query.typeText("Plan")
        waitUntil("Only Beta's Plan matches", in: app) { beta.exists && !alpha.exists }
    }

    /// Opens Settings › About › Multi-Server Lab on the sample servers.
    @MainActor
    private func openSamples(resetsSidebar: Bool, restoreDraft: Bool = false) -> XCUIApplication {
        let app = XCUIApplication.launchWithFixtures(
            defaults: LabSamples.defaults(resetsSidebar: resetsSidebar, restoreDraft: restoreDraft))
        tap("account-button", in: app)
        let sync = app.buttons["settings-page-sync"].firstMatch
        waitUntil("Settings opens", in: app) { sync.exists }
        let about = app.buttons["settings-page-about"].firstMatch
        for _ in 0..<3 where !about.exists { sync.swipeUp() }
        tap("settings-page-about", in: app)
        tap("labs-multi-server-open", in: app)
        tap("Try two sample servers", in: app)
        return app
    }

    /// Taps a button once it is there; XCUITest scrolls to it first.
    @MainActor
    private func tap(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name].firstMatch
        guard waitUntil("\(name) is there", in: app, file: file, line: line, { button.exists && button.isEnabled })
        else { return }
        button.tap()
    }

    /// Switches a workspace in a server's filter menu and closes the menu, which stays open
    /// for more choices.
    @MainActor
    private func switchWorkspace(
        _ name: String, filter: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        tap(filter, in: app, file: file, line: line)
        let named = app.buttons.matching(NSPredicate(format: "label == %@", name))
        var item: XCUIElement?
        waitUntil("The menu offers \(name)", in: app, file: file, line: line) {
            item = named.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
            return item != nil
        }
        item?.tap()
        app.navigationBars["Multi-server test"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        waitUntil("The menu closes", in: app, file: file, line: line) {
            !named.allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
        }
    }
}
#endif

#if os(macOS)
final class MacLabSidebarUITests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testFavoritesAndFoldingSurviveRelaunch() {
        let app = openSamples(resetsSidebar: true)
        let launch = LabSamples.project("shared", LabSamples.alpha)
        let checklist = LabSamples.project("checklist", LabSamples.alpha)
        let favorite = LabSamples.favorite("shared", LabSamples.alpha)
        let alpha = LabSamples.server(LabSamples.alpha)
        waitUntil("Alpha's tree is unfolded, without favorites", in: app) {
            shows(checklist, in: app) && !shows(favorite, in: app)
        }

        click(LabSamples.star("shared", LabSamples.alpha), in: app)
        waitUntil("The favorite is above the servers and still in Alpha's tree", in: app) {
            shows(favorite, in: app) && shows(launch, in: app)
                && app.buttons[favorite].firstMatch.frame.maxY <= app.buttons[alpha].firstMatch.frame.minY
        }
        XCTAssertFalse(shows(LabSamples.favorite("shared", LabSamples.beta), in: app), "Beta shares the ID only")

        click(LabSamples.disclosure("shared", LabSamples.alpha), in: app)
        waitUntil("Folding Launch hides its sub-project only", in: app) {
            shows(launch, in: app) && !shows(checklist, in: app)
        }
        click(alpha, in: app)
        waitUntil("Folding Alpha keeps its favorite and leaves Beta unfolded", in: app) {
            shows(favorite, in: app) && !shows(launch, in: app)
                && shows(LabSamples.project("checklist", LabSamples.beta), in: app)
        }

        app.terminate()
        let relaunched = openSamples(resetsSidebar: false)
        waitUntil("The favorite and the folded server are still there", in: relaunched) {
            shows(favorite, in: relaunched) && shows(alpha, in: relaunched) && !shows(launch, in: relaunched)
        }
        click(alpha, in: relaunched)
        waitUntil("Launch is still folded", in: relaunched) {
            shows(launch, in: relaunched) && !shows(checklist, in: relaunched)
        }
    }

    @MainActor
    func testWorkspaceFilterLeavesTodayAlone() {
        let app = openSamples(resetsSidebar: true)
        let launch = LabSamples.project("shared", LabSamples.alpha)
        let plan = LabSamples.project("planning", LabSamples.alpha)
        waitUntil("Both of Alpha's workspaces show", in: app) { shows(launch, in: app) && shows(plan, in: app) }

        let filter = app.descendants(matching: .any)[LabSamples.workspaces(LabSamples.alpha)].firstMatch
        waitUntil("Alpha's workspace filter can be clicked", in: app) { filter.exists && filter.isHittable }
        filter.click()
        let named = app.menuItems.matching(NSPredicate(format: "title == %@ OR label == %@", "Personal", "Personal"))
        var item: XCUIElement?
        waitUntil("The menu offers Personal", in: app) {
            item = named.allElementsBoundByIndex.first { $0.exists && $0.isHittable }
            return item != nil
        }
        item?.click()
        waitUntil("Only Alpha's Team is left, Beta keeps both", in: app) {
            shows(plan, in: app) && !shows(launch, in: app)
                && shows(LabSamples.project("shared", LabSamples.beta), in: app)
        }

        click("labs-today", in: app)
        waitUntil("Today still shows Alpha's Personal, and not its Team", in: app) {
            app.staticTexts["Alpha · Launch"].firstMatch.exists && app.staticTexts["Beta · Launch"].firstMatch.exists
                && !app.staticTexts["Alpha · Plan"].firstMatch.exists
        }
    }

    /// Opens Settings › About › Multi-Server Lab on the sample servers.
    @MainActor
    private func openSamples(resetsSidebar: Bool) -> XCUIApplication {
        let app = XCUIApplication.launchMac(defaults: LabSamples.defaults(resetsSidebar: resetsSidebar))
        app.pressKey(",", modifierFlags: .command)
        let about = app.toolbars.buttons["About"].firstMatch
        waitUntil("⌘, opens Settings", in: app) { about.exists }
        moveClearOfSystemAlert(app.windows.containing(.button, identifier: "About").firstMatch, in: app)
        about.click()
        click("labs-multi-server-open", in: app)
        click("Try two sample servers", in: app)
        return app
    }

    @MainActor
    private func shows(_ identifier: String, in app: XCUIApplication) -> Bool {
        app.buttons[identifier].firstMatch.exists
    }

    /// Clicks a button once it is there; XCUITest scrolls to it first.
    @MainActor
    private func click(_ name: String, in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[name].firstMatch
        guard waitUntil("\(name) is there", in: app, file: file, line: line, { button.exists }) else { return }
        button.click()
    }
}
#endif
