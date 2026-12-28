import XCTest

#if os(iOS)
/// The selected project stops taking tasks while Quick Add is open for it (issue #59, checklist
/// 2A): the user's role in it goes from editor to viewer, as in a sync.
///
/// The app runs on the regular picker's sample servers, Alpha and Beta. Alpha is open. Its
/// project Launch is shared, and Garden is the user's own. Beta has a Launch of the same ID, which
/// keeps taking tasks. Two more launches have Alpha alone: once with an account of this
/// version, and once with one read from an account file of 1.0.
/// QuickAddDestinationRetryTests and QuickAddModelTests cover the rules below the app.
final class QuickAddRevokedProjectUITests: XCTestCase {
    /// `SwitchingFixture.revokeLaunchNotification`, which this target can't import.
    private static let revokeLaunchNotification = "dayline.fixture.revoke-alpha-launch"
    /// `SwitchingFixture.launchRevokedNotification`.
    private static let launchRevokedNotification = "dayline.fixture.alpha-launch-revoked"

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testProjectTurnedViewOnlyKeepsTheTextUntilAnotherTargetIsChosen() {
        captureWhileLaunchTurnsViewOnly(account: "Alpha", hasOtherServer: true)
    }

    /// `--enrol-server` starts with Alpha alone. Nothing is enrolled here.
    @MainActor
    func testProjectTurnedViewOnlyWithOneAccount() {
        captureWhileLaunchTurnsViewOnly(flags: ["--enrol-server"], account: "Alpha", hasOtherServer: false)
    }

    /// 1.0 kept one account and did not store whether it is encrypted. Its name in the task's
    /// title shows that the app opened the account from that file.
    @MainActor
    func testProjectTurnedViewOnlyWithAProfileFromVersionOne() {
        captureWhileLaunchTurnsViewOnly(flags: ["--profile-from-1.0"], account: "Alpha 1.0", hasOtherServer: false)
    }

    /// Add refuses the project, keeps the text and writes nothing. It never picks another target
    /// itself. Once the user has chosen Garden, the task is saved there, once.
    @MainActor
    private func captureWhileLaunchTurnsViewOnly(flags: [String] = [], account: String, hasOtherServer: Bool) {
        let app = XCUIApplication.launchWithFixtures(
            flags: ["--switching-fixture", "--revocable-alpha-launch"] + flags)
        let line = "Order the invitations"
        let alphaTask = element("task-row-one", in: app)
        let viewerNote = element("viewer-note", in: app)
        let target = element("quick-add-target", in: app)
        let refusal = element("quick-add-error", in: app)
        let serverMenu = app.buttons["capture-destination"].firstMatch
        let added = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", line))

        // Quick Add opens for Launch, which takes tasks.
        selectTab("Projects", in: app)
        guard openProject("launch", in: app),
            waitUntil(
                "\(account)'s Launch lists its task", in: app,
                { alphaTask.exists && alphaTask.label.contains("\(account) only") })
        else { return }
        XCTAssertFalse(viewerNote.exists, "Launch can be edited at first")
        let title = tapAddTask(in: app)
        guard waitUntil("Quick Add adds to Launch", in: app, { target.exists && target.label == "Add to: Launch" }),
            waitUntil(
                hasOtherServer ? "Quick Add offers the other server" : "Quick Add offers no other server", in: app,
                { serverMenu.exists == hasOtherServer }),
            waitUntil(
                "The title has the keyboard focus", in: app,
                { (title.value(forKey: "hasKeyboardFocus") as? Bool) == true }),
            let keyboardWasUp = waitForRestingKeyboard(in: app)
        else { return }
        app.typeText(line)
        waitForValue(line, of: title)

        // The role changes under the open sheet.
        revokeLaunch()
        waitForValue(line, of: title, "The text stays when the role changes")
        XCTAssertEqual(target.label, "Add to: Launch", "The lost target is not replaced")

        // Add refuses.
        guard waitForKeyboard(up: keyboardWasUp, in: app), tapAdd(in: app) else { return }
        let isRefused = waitUntil("Add says that Launch is unavailable and picks nothing else", in: app) {
            refusal.exists && refusal.label.contains("This project is unavailable")
                && target.exists && target.label == "Add to: Launch"
        }
        guard isRefused else { return }
        waitForValue(line, of: title, "The refused text is kept")

        // The user chooses Garden and adds the same text.
        guard chooseGarden(from: target, in: app),
            waitUntil("The refusal was about Launch only", in: app, { !refusal.exists })
        else { return }
        waitForValue(line, of: title, "The text stays with the new target")
        guard tapAdd(in: app) else { return }

        // Launch is behind the sheet, now view-only and without the task.
        let isUnchanged = waitUntil("Quick Add closes over the view-only Launch", in: app) {
            !title.exists && viewerNote.exists && alphaTask.exists
        }
        guard isUnchanged else { return }
        XCTAssertEqual(added.count, 0, "Launch did not get the task")

        // Garden has it once, and the Inbox nothing.
        goBack(in: app)
        guard openProject("garden", in: app),
            waitUntil("Garden lists the task once", in: app, { !alphaTask.exists && added.count == 1 })
        else { return }
        // A project detail can minimize the tab bar to the selected Projects button.
        goBack(in: app)
        let projects = app.tabBars.buttons["Projects"].firstMatch
        if projects.exists, projects.value as? String == "Collapsed" { projects.tap() }
        selectTab("Inbox", in: app)
        let empty = app.buttons["empty-state-add-task"].firstMatch
        waitUntil("The Inbox is empty", in: app) { empty.exists && empty.isHittable && !added.firstMatch.exists }
    }

    // MARK: Helpers

    /// Makes the user a viewer of Launch, and returns once the account says so. The window can
    /// follow a moment later: Add has to refuse either way.
    @MainActor
    private func revokeLaunch() {
        // Listens before asking: the answer is posted once.
        let revoked = XCTDarwinNotificationExpectation(notificationName: Self.launchRevokedNotification)
        CFNotificationCenterPostNotification(
            CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName(Self.revokeLaunchNotification as CFString), nil, nil, true)
        XCTAssertEqual(XCTWaiter.wait(for: [revoked], timeout: UIWait.timeout), .completed, "Launch is view-only")
    }

    /// From the list of the Projects tab.
    @MainActor
    private func openProject(_ id: String, in app: XCUIApplication) -> Bool {
        let row = element("project-row-\(id)", in: app)
        scrollClearOfBottomBars(row, in: app)
        guard waitForStableControl(row, "The project \(id) can be opened", in: app) else { return false }
        row.tap()
        let menu = app.buttons["project-more-menu"].firstMatch
        return waitUntil("The project \(id) opens", in: app) { menu.exists }
    }

    /// Only the menu's buttons can be tapped while it is open. It no longer offers Launch.
    @MainActor
    private func chooseGarden(from target: XCUIElement, in app: XCUIApplication) -> Bool {
        guard waitForStableControl(target, "The target menu can be opened", in: app) else { return false }
        target.tap()
        var garden: XCUIElement?
        let isOffered = waitUntil("The menu offers Garden, and not Launch", in: app) {
            garden = tappableButton(labelled: "Garden", in: app)
            return garden != nil && tappableButton(labelled: "Launch", in: app) == nil
        }
        guard isOffered, let garden else { return false }
        garden.tap()
        return waitUntil("Garden is selected", in: app) { target.exists && target.label == "Add to: Garden" }
    }

    @MainActor
    private func tappableButton(labelled label: String, in app: XCUIApplication) -> XCUIElement? {
        app.buttons.matching(NSPredicate(format: "label == %@", label)).allElementsBoundByIndex
            .first { $0.isHittable }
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

    /// Waits, before the first tap after typing, until the keyboard is where it was before.
    ///
    /// XCUITest types on a virtual hardware keyboard. iOS can put the keyboard on screen away
    /// for it and bring it back a moment after the last letter, and the sheet moves down and up
    /// with it. A tap just then is lost. Add alone can't tell: it also rests while the keyboard
    /// is away. The same as in `RevokedTaskDefaultUITests` and `QuickAddRecoveryUITests`.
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

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }
}
#endif
