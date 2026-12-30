import XCTest

#if os(iOS)
import UIKit

/// Quick Add on iPhone (WP-12, #90), on the English fixture data: one-step capture into
/// the Inbox, the draft surviving termination, "Discard this task?" only for edited
/// drafts, a compact sheet on the keyboard with every chip visible (also at the largest
/// text size), a long title that scrolls at the largest text size, a project hint at the
/// largest text size in English and German, and the target menu.
final class QuickAddTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testLastTodayTaskCelebratesAndUndoRestoresIt() {
        let app = launch(defaults: ["OpenTodoFixtureScenario": "empty", "feedback.sounds": "NO"])
        let heading = app.staticTexts["All done for today."]
        XCTAssertTrue(app.staticTexts["Nothing planned for today"].waitForExistence(timeout: 10))
        XCTAssertFalse(heading.exists)
        let title = openQuickAdd(in: app)
        app.typeText("Book tickets")
        waitForValue("Book tickets", of: title)
        app.typeText("\n")
        let row = taskRows(titled: "Book tickets", in: app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()
        XCTAssertTrue(heading.waitForExistence(timeout: 6))
        app.buttons["undo-button"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(heading.exists)
    }

    /// Ramble from the chip to the saved tasks (issue #11). Sample data offers no speech and no
    /// model, so the note is typed and its lines become the tasks; nothing asks for the
    /// microphone. The name is from the placeholder this replaced: the CI plan lists it.
    @MainActor
    func testRambleReviewsAndAddsTasksFromTypedNote() {
        let app = XCUIApplication.launchWithFixtures()
        let title = openQuickAdd(in: app)
        let chip = app.buttons["quick-add-ramble"].firstMatch
        guard waitForStableControl(chip, "The Ramble chip settles in Quick Add", in: app) else { return }
        chip.tap()
        let note = app.textViews["ramble-note"].firstMatch
        waitUntil("Ramble replaces Quick Add", in: app) { note.exists && !title.exists }
        XCTAssertFalse(app.buttons["ramble-record-more"].exists, "Sample data never records")

        note.tap()
        app.typeText("Order new glasses today\nWater the ferns today")
        let find = app.buttons["ramble-propose"].firstMatch
        waitUntil("The note can be read", in: app) { find.exists && find.isEnabled }
        find.tap()

        let include = app.buttons.matching(identifier: "ramble-include")
        waitUntil("Each line is a task", in: app) { include.count == 2 }
        // Only the first one is wanted.
        include.element(boundBy: 1).tap()
        let add = app.buttons["ramble-add"].firstMatch
        waitUntil("One task can be added", in: app) { add.exists && add.isEnabled }
        add.tap()

        let row = taskRows(titled: "Order new glasses", in: app).firstMatch
        waitUntil("The chosen task is in Today", in: app) { !add.exists && row.exists }
        XCTAssertFalse(taskRows(titled: "Water the ferns", in: app).firstMatch.exists, "The other one isn't added")
    }

    /// Ramble in German (issue #11): "morgen" becomes the date, a proposal's title is corrected
    /// before anything is saved, and only the selected task is added, as corrected.
    @MainActor
    func testRambleAddsOnlyTheCorrectedTaskInGerman() {
        let app = XCUIApplication.launchWithFixtures(defaults: AuditLanguage.german.launchDefaults)
        proposeRambleTasksInGerman(in: app)

        let include = app.buttons.matching(identifier: "ramble-include")
        include.element(boundBy: 1).tap()
        waitUntil("The second task is deselected", in: app) { !include.element(boundBy: 1).isSelected }

        // Put the cursor after the first title, then replace its city.
        let title = element("ramble-title", in: app)
        title.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        waitUntil("The first title has the keyboard", in: app) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        title.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Berlin".count))
        title.typeText("Hamburg")
        waitForValue("Hotel Hamburg", of: title)
        let add = app.buttons["ramble-add"].firstMatch
        waitUntil("The corrected task is the one to add", in: app) {
            include.element(boundBy: 0).label == "Aufgabe übernehmen: Hotel Hamburg" && add.isEnabled
        }
        add.tap()

        // The status counts further tasks, "(+1)": without a count, only this one was added.
        let undo = app.buttons["undo-button"].firstMatch
        waitUntil("Ramble closes and the addition can be undone", in: app) { !add.exists && undo.exists }
        checkUndoStatus("Hinzugefügt: Hotel Hamburg", undo: undo, in: app)
        guard openForAudit(.upcoming, in: app, language: .german) else { return }
        waitUntil("The corrected task is in Upcoming", in: app) {
            taskRows(titled: "Hotel Hamburg", in: app).firstMatch.exists
        }
        for other in ["Hotel Berlin", "Taxi Berlin"] {
            XCTAssertFalse(taskRows(titled: other, in: app).firstMatch.exists, "\(other) isn't added")
        }
    }

    /// Cancelling the German review asks first; discarding adds none of the proposals.
    @MainActor
    func testRambleCancelAddsNothingInGerman() {
        let app = XCUIApplication.launchWithFixtures(defaults: AuditLanguage.german.launchDefaults)
        proposeRambleTasksInGerman(in: app)

        let cancel = app.buttons["ramble-cancel"].firstMatch
        cancel.tap()
        XCTAssertTrue(
            app.staticTexts["Diese Notiz verwerfen?"].firstMatch.waitForPresence(timeout: 5), "Cancel asks first")
        app.buttons["Verwerfen"].firstMatch.tap()
        waitUntil("Discarding closes Ramble", in: app) { !cancel.exists }

        guard openForAudit(.upcoming, in: app, language: .german) else { return }
        // A sample task of the same day: the list has loaded, so a missing row is not a slow one.
        waitUntil("Upcoming shows tomorrow's tasks", in: app) {
            element(AuditLanguage.german.row("prepare-slides"), in: app).exists
        }
        for title in ["Hotel Berlin", "Taxi Berlin"] {
            XCTAssertFalse(taskRows(titled: title, in: app).firstMatch.exists, "\(title) isn't added")
        }
        XCTAssertFalse(app.buttons["undo-button"].exists, "Nothing was added that could be undone")
    }

    // Parser tests reset the draft in teardown. The discard flow has its own UI test.
    @MainActor
    func testRecognisesPriorityOffline() {
        _ = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        let title = openQuickAdd(in: app)
        app.typeText("Review p2")
        waitForValue("Review p2", of: title)

        let priority = element("quick-add-priority", in: app)
        let clear = app.buttons["quick-add-clear-priority"]
        waitUntil("the offline parser shows the Priority 2 chip", in: app) {
            clear.exists && priority.exists && priority.label == "Priority 2" && clear.label == "Keep “p2” as text"
        }
    }

    /// With no priority, the ordinary flag sits next to the deadline's checkered flag.
    @MainActor
    func testDeadlineAndPriorityAreDistinctOffline() {
        _ = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        let title = openQuickAdd(in: app)
        let line = "Report by Friday"
        app.typeText(line)
        waitForValue(line, of: title)

        let deadline = element("quick-add-deadline", in: app)
        let priority = element("quick-add-priority", in: app)
        let clearDeadline = app.buttons["quick-add-clear-deadline"]
        let clearPriority = app.buttons["quick-add-clear-priority"]
        waitUntil("Only the deadline flag has a value and a clear action", in: app) {
            deadline.exists && deadline.label.contains("Deadline") && priority.exists && priority.label == "No Priority"
                && clearDeadline.exists && clearDeadline.label == "Keep “by Friday” as text"
                && !clearPriority.exists
        }
        let flags = XCTAttachment(screenshot: app.screenshot())
        flags.name = "Quick Add deadline and priority"
        flags.lifetime = .keepAlways
        add(flags)
    }

    @MainActor
    func testChangeDeadlineWithoutLeavingQuickAdd() {
        _ = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        let sheet = openSheet(in: app)
        let keyboardTop = sheet.keyboard.frame.minY
        // Choose a different day even when tomorrow is January 21.
        let calendar = Calendar(identifier: .gregorian)
        let line = calendar.component(.day, from: Date()) == 20 ? "Report by jan 22" : "Report by jan 21"
        app.typeText(line)
        waitForValue(line, of: sheet.title)
        let deadline = element("quick-add-deadline", in: app)
        XCTAssertTrue(deadline.waitForExistence(timeout: 5))
        waitUntilSettled(sheet, keyboardTop: keyboardTop, "The deadline is ready", in: app)
        let due = sheet.date.label
        deadline.tap()
        let tomorrow = element("deadline-choice-tomorrow", in: app)
        let opened = tomorrow.waitForExistence(timeout: 5)
        let picker = XCTAttachment(screenshot: app.screenshot())
        picker.name = "Quick Add after tapping Deadline"
        picker.lifetime = .keepAlways
        add(picker)
        XCTAssertTrue(opened)
        guard opened else { return }
        tomorrow.tap()
        waitUntil("A new deadline leaves the plan alone", in: app) {
            deadline.exists && deadline.label.contains("Tomorrow") && sheet.date.label == due
        }
        waitForValue("Report", of: sheet.title)
        waitUntilSettled(sheet, keyboardTop: keyboardTop, "The keyboard is ready for more text", in: app)
        let changed = XCTAttachment(screenshot: app.screenshot())
        changed.name = "Quick Add after choosing tomorrow"
        changed.lifetime = .keepAlways
        add(changed)

        deadline.tap()
        let remove = element("deadline-choice-none", in: app)
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        waitUntil("Removing the deadline dismisses its picker and keeps the plan", in: app) {
            !remove.exists && !deadline.exists && sheet.date.label == due
        }
        waitUntilSettled(sheet, keyboardTop: keyboardTop, "Removing a deadline returns to typing", in: app)
        app.typeText(" by Friday")
        waitUntil("The next deadline does not reopen the picker", in: app) {
            deadline.exists && !remove.exists && sheet.keyboard.exists
        }
        waitUntilSettled(sheet, keyboardTop: keyboardTop, "The new deadline stays in Quick Add", in: app)
        XCTAssertFalse(remove.exists)
    }

    /// Offline, the device reads a date and a time in English and in German (issue #350).
    @MainActor
    func testRecognisesDateAndTimeOffline() {
        _ = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        let title = openQuickAdd(in: app)
        app.typeText("Call Anna tomorrow 15 Uhr")
        waitForValue("Call Anna tomorrow 15 Uhr", of: title)

        let date = element("quick-add-date", in: app)
        waitUntil("the offline parser sets the date chip to tomorrow at 15:00", in: app) {
            // "15:00" or "3:00 PM", as the simulator's region writes the time.
            date.exists && date.label.contains("Tomorrow")
                && (date.label.contains("15:00") || date.label.contains("3:00"))
        }
    }

    /// Todoist's short forms and a `#name` that matches no project (issue #427): `tom` sets
    /// the date at 09:00, and the hint says why the project was not applied.
    @MainActor
    func testRecognisesShortFormsAndExplainsUnknownProject() {
        _ = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        let title = openQuickAdd(in: app)
        app.typeText("parser test tom at 09:00 p1 #nosuchproject")
        waitForValue("parser test tom at 09:00 p1 #nosuchproject", of: title)

        let date = element("quick-add-date", in: app)
        let priority = element("quick-add-priority", in: app)
        waitUntil("the device reads `tom at 09:00` and `p1`", in: app) {
            date.exists && date.label.contains("Tomorrow")
                && (date.label.contains("09:00") || date.label.contains("9:00"))
                && priority.exists && priority.label == "Priority 1"
        }
        let hint = element("quick-add-project-hint", in: app)
        waitUntil("the hint names the words that matched no project", in: app) {
            hint.exists && hint.label.contains("#nosuchproject")
        }
    }

    /// The English word in smart quotes is part of the title. Remove the German date
    /// and priority independently, then check what Return actually puts in the Inbox.
    @MainActor
    func testKeepingQuotedWordsAndClearedChipsOffline() {
        let cleanup = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        selectTab("Inbox", in: app)
        let sheet = openSheet(in: app)
        let keyboardTopBeforeTyping = sheet.keyboard.frame.minY
        let line = "Read “today” morgen p3"
        app.typeText(line)
        waitForValue(line, of: sheet.title)
        let date = app.buttons["quick-add-clear-due"].firstMatch
        let priority = app.buttons["quick-add-clear-priority"].firstMatch
        guard
            waitUntil(
                "Only the unquoted date and priority are applied", in: app,
                {
                    date.exists && priority.exists && sheet.date.label.contains("Tomorrow")
                        && date.label.contains("morgen") && sheet.priority.label == "Priority 3"
                })
        else { return }
        // The chips can appear while the software keyboard is still returning after typeText.
        waitUntilSettled(
            sheet, keyboardTop: keyboardTopBeforeTyping, "The sheet settles before clearing the priority", in: app)
        priority.tap()
        XCTAssertTrue(priority.waitForNonExistence(timeout: 5))
        XCTAssertTrue(date.isHittable)
        date.tap()
        XCTAssertTrue(date.waitForNonExistence(timeout: 5))
        waitForValue(line, of: sheet.title)
        sheet.title.tap()
        app.typeText("\n")
        XCTAssertTrue(sheet.title.waitForNonExistence(timeout: 8))
        selectTab("Today", in: app)
        XCTAssertFalse(taskRows(titled: line, in: app).firstMatch.exists)
        selectTab("Inbox", in: app)
        let rows = taskRows(titled: line, in: app)
        XCTAssertTrue(rows.firstMatch.waitForPresence(timeout: 8))
        XCTAssertEqual(rows.count, 1)
        cleanup.draftWasDiscarded()
    }

    @MainActor
    func testOfflineQuickAddAndCompleteInInbox() {
        _ = addQuickAddDraftCleanup()
        let app = launch(defaults: ["OpenTodoFixtureScenario": "offline", "OpenTodoResetSettings": "YES"])
        selectTab("Inbox", in: app)
        let title = openQuickAdd(in: app)
        let name = "Collect the parcel"
        app.typeText(name)
        waitForValue(name, of: title)
        app.typeText("\n")
        let rows = taskRows(titled: name, in: app)
        let row = rows.firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertEqual(rows.count, 1)
        row.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 38, dy: 28)).tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.buttons["undo-button"].waitForExistence(timeout: 3))
    }

    @MainActor
    func testBuyMilkLandsInInboxInOneStep() {
        let app = launch()
        selectTab("Inbox", in: app)
        XCTAssertTrue(element("task-row-fixture-en-buy-milk", in: app).waitForExistence(timeout: 10))
        let buyMilkRows = taskRows(titled: "Buy milk", in: app)
        let before = buyMilkRows.count

        let title = openQuickAdd(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].isEnabled, "An empty title can't be saved")
        app.typeText("Buy milk")
        waitForValue("Buy milk", of: title)
        app.typeText("\n")

        // The confirmation goes away on its own (TransientUI.swift): check it first.
        checkTransientUI(element("quick-add-confirmation", in: app)) {
            let confirmation = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label CONTAINS %@", "Added to Inbox")).firstMatch
            XCTAssertTrue(confirmation.exists, "The confirmation says where the task went")
            XCTAssertTrue(
                title.waitForNonExistence(timeout: 5),
                "Return saves and closes (title is \(String(describing: title.value)))"
            )
            XCTAssertTrue(wait(until: buyMilkRows.count > before), "The new task is in the Inbox")
        }
    }

    /// Letters typed one by one stay in order (issue #191): on the Mac the insertion point
    /// jumped to the start after the first letter (`R`, `ep` → `epR`) because Quick Add
    /// asked for the title's focus again. The pauses span the focus retries (6 × 300 ms).
    @MainActor
    func testLettersTypedOneByOneStayInOrder() {
        // Discard confirmation has its own test. Reset the draft even if typing fails.
        _ = addQuickAddDraftCleanup()
        let app = launch()
        let title = openQuickAdd(in: app)

        var typed = ""
        for letter in ["R", "e", "p", "o"] {
            app.typeText(letter)
            typed += letter
            waitForValue(typed, of: title, "The title reads \(typed)")
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        waitForValue("Repo", of: title, "Nothing moved later")
    }

    @MainActor
    func testKilledAppRestoresDraft() {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch()
        let title = openQuickAdd(in: app)
        app.typeText("Call the plumber about the leak")
        waitForValue("Call the plumber about the leak", of: title)

        // As when the user swipes the app away: it leaves the foreground first, which
        // writes the draft at once (Quick Add writes it at most twice a second while
        // typing, WP-61), then it is killed.
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(
            app.wait(for: .runningBackground, timeout: 10) || app.state == .runningBackgroundSuspended,
            "The app went to the background")
        app.terminate()
        // Without resetting the navigation, which would discard the draft.
        let relaunched = XCUIApplication.launchWithFixtures(resetsNavigation: false)

        let restored = element("quick-add-title", in: relaunched)
        waitUntil("Quick Add opens again with the draft", in: relaunched) { restored.exists }
        waitForValue("Call the plumber about the leak", of: restored, "The draft is restored")

        relaunched.buttons["quick-add-cancel"].tap()
        let discard = relaunched.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForPresence(timeout: 5), "An edited draft asks before it is discarded")
        discard.tap()
        XCTAssertTrue(restored.waitForNonExistence(timeout: 5))
        draftCleanup.draftWasDiscarded()
    }

    @MainActor
    func testDiscardConfirmationOnlyForEditedDrafts() {
        let app = launch()

        // Unedited: Cancel closes at once.
        var title = openQuickAdd(in: app)
        app.buttons["quick-add-cancel"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Discard this task?"].exists)

        // Edited: Cancel asks "Discard this task?"; Discard drops the draft.
        title = openQuickAdd(in: app)
        app.typeText("Buy milk")
        waitForValue("Buy milk", of: title)
        app.buttons["quick-add-cancel"].tap()
        XCTAssertTrue(app.staticTexts["Discard this task?"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(title.exists, "Asking keeps the sheet and the text")
        app.buttons["Discard"].firstMatch.tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))

        // The discarded text is gone.
        title = openQuickAdd(in: app)
        XCTAssertFalse(app.buttons["quick-add-save"].isEnabled)
        app.buttons["quick-add-cancel"].tap()
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testSheetIsCompactOnTheKeyboard() {
        let app = launch()
        let sheet = openSheet(in: app)

        sheet.assertVisible(in: app)
        let title = sheet.title.frame
        XCTAssertLessThan(title.height, 80, "The title is one line high, not a tall empty box (\(title))")
        XCTAssertLessThan(sheet.date.frame.minY - title.maxY, 40, "The chips follow the title without a gap")
        // On iOS 26/27 a sheet below the large detent floats with its own rounded inset: on
        // an iPhone 18 Pro (iOS 27.0) Add's bottom was 56 pt above the keyboard (about 30 pt
        // of system space between sheet and keyboard, about 26 pt inside the sheet: our
        // 12 pt padding plus the sheet's inset). So the bound covers that system margin,
        // not an edge-to-edge sheet. The sheet container isn't reachable as an element, so
        // Add's distance to the sheet's own bottom isn't checked separately.
        let keyboardGap = sheet.keyboard.frame.minY - sheet.add.frame.maxY
        XCTAssertGreaterThan(keyboardGap, 0, "Add is above the keyboard")
        XCTAssertLessThan(keyboardGap, 72, "The sheet sits on the keyboard")
        XCTAssertLessThan(
            sheet.keyboard.frame.minY - title.minY, 320,
            "The sheet is only as tall as its content (title at \(title.minY), keyboard at \(sheet.keyboard.frame.minY))"
        )
    }

    @MainActor
    func testChipsVisibleAtLargestTextSize() {
        let app = launch(defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"])
        let sheet = openSheet(in: app)
        sheet.assertVisible(in: app)
    }

    /// At the largest text size a long title is taller than the room above the keyboard
    /// (issue #270): the title and chips scroll, so the title can be read from its first
    /// word to the chips below it, while the target, Cancel and Add stay above the
    /// keyboard.
    @MainActor
    func testLongTitleScrollsAtLargestTextSize() {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = launch(defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"])
        let sheet = openSheet(in: app)
        let keyboardTopBeforeTyping = sheet.keyboard.frame.minY
        let long = "Sort through the boxes in the basement and take the broken lamp to the recycling centre"
        app.typeText(long)
        waitForValue(long, of: sheet.title)
        // XCUITest types on a virtual hardware keyboard, so iOS puts the keyboard on screen
        // away and brings it back about a second after the last letter. Until then the sheet
        // has the whole screen, and nothing below would measure the room above the keyboard.
        waitUntilSettled(
            sheet, keyboardTop: keyboardTopBeforeTyping, "The keyboard is back and the sheet settles above it", in: app)

        let keyboardTop = sheet.keyboard.frame.minY
        for (name, control) in [("Target", sheet.target), ("Cancel", sheet.cancel), ("Add", sheet.add)] {
            XCTAssertTrue(control.isHittable, "\(name) can be tapped (\(control.frame))")
            XCTAssertLessThanOrEqual(
                control.frame.maxY, keyboardTop + 0.5, "\(name) isn't under the keyboard (\(control.frame))")
        }
        // The rows below the scrolling part start with the target.
        let barTop = min(sheet.target.frame.minY, sheet.cancel.frame.minY)
        let window = app.windows.firstMatch.frame

        // Back to the start (the title stops moving): its first line is on screen and the
        // chips are below the visible part, so the title really is taller than the room.
        var lastTop = CGFloat.nan
        XCTAssertTrue(
            scroll(in: app, barTop: barTop, towardsEnd: false) {
                let top = sheet.title.frame.minY
                defer { lastTop = top }
                return abs(top - lastTop) <= 0.5 && sheet.date.frame.minY >= barTop - 0.5
            }, "The title stops at its start (\(sheet.title.frame))")
        XCTAssertGreaterThanOrEqual(sheet.title.frame.minY, window.minY, "The first line is on screen")
        XCTAssertGreaterThanOrEqual(
            sheet.date.frame.minY, barTop - 0.5, "The long title fills the room (date at \(sheet.date.frame))")

        // To the end: the chips come up above the target, Cancel and Add.
        XCTAssertTrue(
            scroll(in: app, barTop: barTop, towardsEnd: true) {
                sheet.date.frame.maxY <= barTop + 0.5 && sheet.date.isHittable
            }, "The chips can be scrolled to (date at \(sheet.date.frame), rows below at \(barTop))")
        XCTAssertLessThanOrEqual(sheet.title.frame.maxY, barTop + 0.5, "The title's end is above the rows below")
        XCTAssertTrue(sheet.add.isHittable, "Add stays in place")

        sheet.cancel.tap()
        let discard = app.buttons["Discard"].firstMatch
        XCTAssertTrue(discard.waitForPresence(timeout: 5))
        discard.tap()
        XCTAssertTrue(sheet.title.waitForNonExistence(timeout: 5))
        draftCleanup.draftWasDiscarded()
    }

    /// At the largest text size, with the keyboard up, a project hint appears under the
    /// title (issue #3, design audit #35). The sheet's measured height then has to keep the
    /// target, Cancel and Add above the keyboard. The hint has to stay inside the window,
    /// and the priority chip's × has to stay in reach: scrolling shows it above the rows
    /// below, and tapping it removes the priority but keeps the words.
    @MainActor
    func testProjectHintKeepsControlsReachableAtLargestTextSize() {
        assertProjectHintKeepsControlsReachable(
            in: .english, typing: "Renew passport p1 #nosuchproject", unknownProject: "#nosuchproject")
    }

    /// ``testProjectHintKeepsControlsReachableAtLargestTextSize()`` in German, whose
    /// hint and labels are longer.
    @MainActor
    func testProjectHintKeepsControlsReachableAtLargestTextSizeInGerman() {
        assertProjectHintKeepsControlsReachable(
            in: .german, typing: "Reisepass erneuern p1 #gibtsnicht", unknownProject: "#gibtsnicht")
    }

    @MainActor
    func testTargetMenuChangesTarget() {
        let app = launch()
        selectTab("Inbox", in: app)
        let sheet = openSheet(in: app)
        XCTAssertEqual(sheet.target.label, "Add to: Inbox")

        sheet.target.tap()
        let home = app.buttons.matching(NSPredicate(format: "label == %@", "Home"))
        XCTAssertTrue(home.firstMatch.waitForExistence(timeout: 5), "The menu lists the projects")
        let item = home.allElementsBoundByIndex.first { $0.isHittable } ?? home.firstMatch
        item.tap()
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "Add to: Home"), object: sheet.target)
        XCTAssertEqual(
            XCTWaiter.wait(for: [changed], timeout: 5), .completed, "The target is Home (\(sheet.target.label))")

        sheet.title.tap()
        app.typeText("Water the tomatoes")
        waitForValue("Water the tomatoes", of: sheet.title)
        sheet.add.tap()
        let confirmation = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Added to Home")).firstMatch
        checkTransientUI(confirmation, "The task went to Home") {
            XCTAssertTrue(sheet.title.waitForNonExistence(timeout: 5), "Add saves and closes")
        }
    }

    // MARK: - Helpers

    /// Opens Ramble from Quick Add, types a German note and waits for its two proposals, "Hotel
    /// Berlin" and "Taxi Berlin", both for tomorrow. Sample data has no speech and no model, so
    /// the lines become the tasks. Names and "morgen" are typed, so that autocorrection has
    /// nothing to change on an English keyboard either.
    @MainActor
    private func proposeRambleTasksInGerman(
        in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line
    ) {
        let title = openQuickAdd(in: app, file: file, line: line)
        let chip = app.buttons["quick-add-ramble"].firstMatch
        guard waitForStableControl(chip, "The Ramble chip settles in Quick Add", in: app, file: file, line: line)
        else { return }
        chip.tap()
        let note = app.textViews["ramble-note"].firstMatch
        waitUntil("Ramble replaces Quick Add", in: app, file: file, line: line) { note.exists && !title.exists }
        XCTAssertFalse(app.buttons["ramble-record-more"].exists, "Sample data never records", file: file, line: line)

        let typed = "Hotel Berlin morgen\nTaxi Berlin morgen"
        note.tap()
        app.typeText(typed)
        waitForValue(typed, of: note, file: file, line: line)
        let find = app.buttons["ramble-propose"].firstMatch
        waitUntil("The note can be read", in: app, file: file, line: line) { find.exists && find.isEnabled }
        XCTAssertEqual(find.label, "Aufgaben finden", "Ramble is in German", file: file, line: line)
        find.tap()

        let planned = app.buttons.matching(
            NSPredicate(
                format: "identifier == 'ramble-details' AND label == %@", "Projekt und Datum: Eingang · Morgen"))
        waitUntil("Each line is a task for tomorrow", in: app, file: file, line: line) { planned.count == 2 }
    }

    /// Types `typed` at the largest text size in `language`, offline, so the device reads
    /// `p1` and explains `unknownProject`. Then it checks what
    /// ``testProjectHintKeepsControlsReachableAtLargestTextSize()`` describes and discards
    /// the draft. The checks use identifiers and the typed words, so they hold in both
    /// languages.
    @MainActor
    private func assertProjectHintKeepsControlsReachable(
        in language: AuditLanguage, typing typed: String, unknownProject: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let draftCleanup = addQuickAddDraftCleanup()
        let app = XCUIApplication.launchWithFixtures(
            defaultPairs: Array(language.launchDefaults) + [
                (key: "OpenTodoFixtureScenario", value: "offline"),
                (key: "OpenTodoResetSettings", value: "YES"),
                (key: "UIPreferredContentSizeCategoryName", value: "UICTContentSizeCategoryAccessibilityXXXL"),
            ],
            flags: [], resetsNavigation: true)
        let sheet = openSheet(in: app)
        let keyboardTopBeforeTyping = sheet.keyboard.frame.minY
        // Insert the complete hint in one edit. XCUITest typeText swaps out the
        // software keyboard as the AX5 sheet is resizing for the new hint.
        UIPasteboard.general.string = typed
        let paste = app.descendants(matching: .any).matching(NSPredicate(
            format: "label IN %@ AND (elementType == %d OR elementType == %d)",
            ["Paste", "Einsetzen", "Einfügen"] as NSArray, XCUIElement.ElementType.menuItem.rawValue,
            XCUIElement.ElementType.button.rawValue)).firstMatch
        sheet.title.tap()
        if !paste.waitForExistence(timeout: 3) { sheet.title.press(forDuration: 1) }
        guard waitForStableControl(paste, "The title offers Paste", in: app) else { return }
        paste.tap()
        waitForValue(typed, of: sheet.title, file: file, line: line)

        let hint = element("quick-add-project-hint", in: app)
        let clearPriority = app.buttons["quick-add-clear-priority"].firstMatch
        waitUntil("The hint names \(unknownProject) and p1 set a priority", in: app, file: file, line: line) {
            hint.exists && hint.label.contains(unknownProject) && clearPriority.exists
        }
        // The hint changes the sheet height while the software keyboard stays up.
        waitUntilSettled(
            sheet, keyboardTop: keyboardTopBeforeTyping, "The sheet settles above the keyboard with the hint",
            in: app, file: file, line: line)

        let window = app.windows.firstMatch.frame
        let keyboardTop = sheet.keyboard.frame.minY
        for (name, control) in [("Target", sheet.target), ("Cancel", sheet.cancel), ("Add", sheet.add)] {
            XCTAssertTrue(control.isHittable, "\(name) can be tapped (\(control.frame))", file: file, line: line)
            XCTAssertLessThanOrEqual(
                control.frame.maxY, keyboardTop + 0.5, "\(name) isn't under the keyboard (\(control.frame))",
                file: file, line: line)
        }
        let barTop = min(sheet.target.frame.minY, sheet.cancel.frame.minY)

        // The hint wraps inside the window: no line runs past either edge.
        XCTAssertTrue(
            scroll(in: app, barTop: barTop, towardsEnd: true) {
                hint.isHittable && hint.frame.maxY <= barTop + 0.5
            }, "The hint can be scrolled into view (hint at \(hint.frame), rows below at \(barTop))",
            file: file, line: line)
        XCTAssertGreaterThanOrEqual(
            hint.frame.minX, window.minX - 0.5, "The hint isn't cut off on the left (\(hint.frame))", file: file,
            line: line)
        XCTAssertLessThanOrEqual(
            hint.frame.maxX, window.maxX + 0.5, "The hint isn't cut off on the right (\(hint.frame))", file: file,
            line: line)

        // The hint pushes the chips down: their × is still in reach above the rows below.
        XCTAssertTrue(
            scroll(in: app, barTop: barTop, towardsEnd: true) {
                clearPriority.isHittable && clearPriority.frame.maxY <= barTop + 0.5
            }, "The priority's × can be scrolled to (× at \(clearPriority.frame), rows below at \(barTop))",
            file: file, line: line)
        clearPriority.tap()
        waitUntil("The × removes the priority", in: app, file: file, line: line) { !clearPriority.exists }
        waitForValue(typed, of: sheet.title, "The words stay as text", file: file, line: line)
        XCTAssertTrue(sheet.add.isHittable, "Add stays in place", file: file, line: line)
        XCTAssertTrue(sheet.cancel.isHittable, "Cancel stays in place", file: file, line: line)

        sheet.cancel.tap()
        let discard = app.buttons.matching(NSPredicate(format: "label IN %@", ["Discard", "Verwerfen"])).firstMatch
        XCTAssertTrue(
            discard.waitForExistence(timeout: 5), "Cancel asks to discard the edited draft", file: file, line: line)
        discard.tap()
        XCTAssertTrue(sheet.title.waitForNonExistence(timeout: 5), file: file, line: line)
        draftCleanup.draftWasDiscarded()
    }

    /// Drags vertically inside Quick Add's scrolling part, just above the rows at the
    /// bottom (`barTop`), until `done` holds; at most eight drags. `towardsEnd` moves the
    /// content up, to the chips; otherwise down, to the title's start. The drags run in
    /// the trailing margin, where no chip reaches: a press on the Priority or Repeat chip
    /// is the menu's, so a drag that starts there doesn't scroll (audit AX5).
    @MainActor
    private func scroll(
        in app: XCUIApplication, barTop: CGFloat, towardsEnd: Bool, until done: () -> Bool
    ) -> Bool {
        let window = app.windows.firstMatch.frame
        let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
        let x = window.width - 12
        let near = barTop - window.minY - 30
        let far = near - 150
        for _ in 0..<8 {
            if done() { return true }
            let start = origin.withOffset(CGVector(dx: x, dy: towardsEnd ? near : far))
            let end = origin.withOffset(CGVector(dx: x, dy: towardsEnd ? far : near))
            start.press(forDuration: 0.1, thenDragTo: end)
            RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        }
        return done()
    }

    /// English fixture data on Today, without a draft an earlier run left behind.
    @MainActor
    private func launch(defaults: KeyValuePairs<String, String> = [:]) -> XCUIApplication {
        .launchWithFixtures(defaults: defaults)
    }

    /// The open Quick Add sheet: its title, chips, bottom row, and the keyboard.
    @MainActor
    private struct Sheet {
        let title: XCUIElement
        let date: XCUIElement
        let priority: XCUIElement
        let target: XCUIElement
        let cancel: XCUIElement
        let add: XCUIElement
        let keyboard: XCUIElement

        var controls: [(String, XCUIElement)] {
            [
                ("Title", title), ("Date", date), ("Priority", priority), ("Target", target),
                ("Cancel", cancel), ("Add", add),
            ]
        }

        /// Each control can be tapped and lies inside the window's width and above the
        /// keyboard: nothing is clipped or hidden.
        func assertVisible(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line) {
            let window = app.windows.firstMatch.frame
            let keyboardTop = keyboard.frame.minY
            for (name, control) in controls {
                let frame = control.frame
                XCTAssertTrue(control.isHittable, "\(name) can be tapped (\(frame))", file: file, line: line)
                XCTAssertGreaterThanOrEqual(
                    frame.minX, window.minX - 0.5, "\(name) isn't cut off on the left (\(frame))", file: file,
                    line: line)
                XCTAssertLessThanOrEqual(
                    frame.maxX, window.maxX + 0.5, "\(name) isn't cut off on the right (\(frame))", file: file,
                    line: line)
                XCTAssertLessThanOrEqual(
                    frame.maxY, keyboardTop + 0.5, "\(name) isn't under the keyboard (\(frame))", file: file,
                    line: line)
            }
        }
    }

    /// Opens Quick Add and waits until the keyboard is up and the sheet has settled on it.
    @MainActor
    private func openSheet(in app: XCUIApplication) -> Sheet {
        let title = openQuickAdd(in: app)
        let sheet = Sheet(
            title: title,
            date: element("quick-add-date", in: app),
            priority: element("quick-add-priority", in: app),
            target: element("quick-add-target", in: app),
            cancel: element("quick-add-cancel", in: app),
            add: element("quick-add-save", in: app),
            keyboard: app.keyboards.firstMatch)
        // Checked together: `waitForExistence` takes a second even for what is there already.
        var missing: [String] = []
        waitUntil("The keyboard and every control are there (missing: \(missing))", in: app) {
            missing = (sheet.controls + [("Keyboard", sheet.keyboard)]).filter { !$0.1.exists }.map(\.0)
            return missing.isEmpty
        }
        waitUntilSettled(sheet, "The sheet settles above the keyboard", in: app)
        return sheet
    }

    /// XCUITest can expose a keyboard accessory strip while the software keyboard is
    /// hidden. Require the full keyboard and the fixed controls to settle together.
    @MainActor
    private func waitUntilSettled(
        _ sheet: Sheet, keyboardTop: CGFloat? = nil, _ what: String, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        var previous: [CGRect] = []
        waitUntil("\(what) (keyboard, Add, target: \(previous))", in: app, file: file, line: line) {
            guard sheet.keyboard.exists else {
                previous = []
                return false
            }
            let keyboard = sheet.keyboard.frame
            let add = sheet.add.frame
            let target = sheet.target.frame
            guard keyboard.height > 100, keyboard.minY <= (keyboardTop ?? .infinity) + 0.5,
                add.maxY <= keyboard.minY + 0.5, target.maxY <= keyboard.minY + 0.5
            else {
                previous = []
                return false
            }
            let current = [keyboard, add, target]
            defer { previous = current }
            return previous == current
        }
    }

    /// Taps Add task and returns the title field, checking that it has the keyboard focus.
    /// Each step waits for its condition, not a fixed time (UIWait.swift, issue #302).
    @MainActor
    private func openQuickAdd(in app: XCUIApplication, file: StaticString = #filePath, line: UInt = #line)
        -> XCUIElement
    {
        let title = tapAddTask(in: app, file: file, line: line)
        // The first keyboard on a freshly booted simulator can take several seconds.
        waitUntil("The title is focused on open", in: app, file: file, line: line) {
            (title.value(forKey: "hasKeyboardFocus") as? Bool) == true
        }
        return title
    }

    @MainActor
    private func taskRows(titled title: String, in app: XCUIApplication) -> XCUIElementQuery {
        app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-row-' AND label BEGINSWITH %@", title))
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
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

    @MainActor
    private func wait(until condition: @autoclosure () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return condition()
    }
}
#endif
