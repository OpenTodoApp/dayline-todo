import XCTest

#if os(iOS)
/// The iPhone task detail (WP-37, issue #66; chips, issue #318) on the English fixture
/// data: the + chip adds When, Deadline, Priority, Labels, Where and a reminder, each
/// saves at once and is undoable, a chip's × clears it, the list row shows the new values,
/// Undo says what it undoes (issue #178), and every chip is reachable with a VoiceOver
/// label and value at the largest accessibility size.
final class TaskDetailTests: XCTestCase {
    @MainActor
    func testCancelNoteComparisonPreservesBothVersions() {
        let app = XCUIApplication.launchWithFixtures(flags: ["--fixture-note-conflict"])
        let row = element("task-row-fixture-en-call-plumber", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 12))
        row.tap()
        let compare = app.buttons["note-draft-compare"].firstMatch
        for action in ["note-draft-cancel", "note-draft-keep-stored"] {
            XCTAssertTrue(compare.waitForPresence(timeout: 10))
            compare.tap()
            let button = app.buttons[action].firstMatch
            XCTAssertTrue(button.waitForExistence(timeout: 10))
            XCTAssertTrue(app.staticTexts["Water before breakfast"].firstMatch.exists)
            XCTAssertTrue(app.staticTexts["Water after sunset"].firstMatch.exists)
            button.tap()
            XCTAssertTrue(button.waitForNonExistence(timeout: 10))
        }
        XCTAssertTrue(compare.waitForNonExistence(timeout: 10))
    }

    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testPriorityAndWhenSaveUndoAndShowInTheList() {
        let app = launch()
        tab("Projects", in: app).tap()
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()
        let row = element("task-row-fixture-en-onboarding-guide", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 5))
        row.tap()

        // The breadcrumb above the title says where the task is.
        let breadcrumb = element("task-detail-project", in: app)
        XCTAssertTrue(breadcrumb.waitForExistence(timeout: 5), "The breadcrumb is above the title")
        XCTAssertTrue(wait(for: breadcrumb, valueContaining: "Work"), "The breadcrumb names the project")

        // When: no chip without a plan; + › When opens the When sheet; Tomorrow applies
        // and closes it, and the chip appears.
        let when = element("task-detail-when", in: app)
        XCTAssertFalse(when.exists, "No When chip without a plan")
        add(["task-detail-add-when": "When"], in: app)
        let tomorrow = app.buttons["when-choice-tomorrow"].firstMatch
        XCTAssertTrue(tomorrow.waitForPresence(timeout: 5), "+ › When opens the When sheet")
        tomorrow.tap()
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5), "Picking a choice closes the sheet")
        XCTAssertTrue(when.waitForExistence(timeout: 5), "The When chip appears")
        XCTAssertTrue(wait(for: when, valueContaining: "Tomorrow"), "The When chip shows the new plan")

        // Priority: + › Priority, a menu of "Priority 1" … "No Priority".
        let priority = element("task-detail-priority", in: app)
        XCTAssertFalse(priority.exists, "No Priority chip without a priority")
        add(["task-detail-add-priority": "Priority", "": "Priority 1"], in: app)
        // Undo (in the toolbar on a pushed detail) goes away on its own: read it first,
        // then the slower check of the saved value (issue #129).
        let undo = app.buttons["undo-button"]
        checkTransientUI(undo, "The change can be undone") {
            XCTAssertTrue(wait(for: priority, valueContaining: "Priority 1"), "The priority is saved at once")
        }
        // Undo restores the priority: no priority, so no chip.
        undo.tap()
        XCTAssertTrue(priority.waitForNonExistence(timeout: 5), "Undo removes the priority again")
        XCTAssertTrue(wait(for: when, valueContaining: "Tomorrow"), "Undo reverted only the priority")

        add(["task-detail-add-priority": "Priority", "": "Priority 2"], in: app)
        XCTAssertTrue(wait(for: priority, valueContaining: "Priority 2"))

        // Back on the project's list, the row says both.
        goBack(in: app)
        let updated = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@ AND label CONTAINS %@",
                "Read the onboarding guide", "Tomorrow", "Priority 2")
        ).firstMatch
        XCTAssertTrue(updated.waitForExistence(timeout: 5), "The row shows the new date and priority")
    }

    /// A date typed into the title is offered as a suggestion chip (issue #350): nothing
    /// is set before the tap, the tap sets When, the title keeps its words, and Undo takes
    /// the date away again.
    @MainActor
    func testDateTypedIntoTheTitleIsOfferedForWhen() {
        let app = launch()
        tab("Projects", in: app).tap()
        let work = element("project-row-fixture-en-project-work", in: app)
        XCTAssertTrue(work.waitForPresence(timeout: 10))
        work.tap()
        let row = element("task-row-fixture-en-onboarding-guide", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 5))
        row.tap()

        let title = element("task-title-field", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))
        let suggestion = element("task-detail-when-suggestion", in: app)
        let when = element("task-detail-when", in: app)
        XCTAssertFalse(suggestion.exists, "Nothing is suggested for the title as it was")
        XCTAssertFalse(when.exists, "The task has no plan")

        // Spaces on both sides: the word stands alone wherever the tap put the cursor.
        title.tap()
        app.typeText(" tomorrow ")
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "The typed date is offered below the title")
        XCTAssertTrue(
            suggestion.label.localizedCaseInsensitiveContains("tomorrow"),
            "The chip says what it sets: \(suggestion.label)")
        XCTAssertFalse(when.exists, "Nothing is set before the tap")

        suggestion.tap()
        XCTAssertTrue(when.waitForExistence(timeout: 5), "The tap sets When")
        XCTAssertTrue(wait(for: when, valueContaining: "Tomorrow"), "When is tomorrow")
        XCTAssertTrue(suggestion.waitForNonExistence(timeout: 5), "The applied suggestion goes away")
        XCTAssertTrue(
            (title.value as? String)?.contains("tomorrow") == true,
            "The title keeps its words: \(String(describing: title.value))")

        let undo = app.buttons["undo-button"]
        XCTAssertTrue(undo.waitForPresence(timeout: 5), "Setting When can be undone")
        undo.tap()
        XCTAssertTrue(when.waitForNonExistence(timeout: 5), "Undo removes the date again")
        XCTAssertTrue(
            (title.value as? String)?.contains("tomorrow") == true, "Undo reverted only the date")
    }

    /// Notes are formatted when reading; a tap opens the raw text in the field, and
    /// leaving the field shows the formatted notes again (issue #391).
    @MainActor
    func testNotesAreFormattedAndATapOpensTheRawText() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-weekend-ideas", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()
        let title = element("task-title-field", in: app)
        XCTAssertTrue(title.waitForExistence(timeout: 5))

        let formatted = element("task-notes-formatted", in: app)
        let field = element("task-notes-field", in: app)
        XCTAssertTrue(formatted.waitForExistence(timeout: 5), "Notes that are not being edited are formatted")
        // The formatted notes can appear before the collapsed field leaves the
        // accessibility tree: wait for it, as at the end of this test.
        XCTAssertTrue(field.waitForNonExistence(timeout: 5), "The raw text is not offered while reading")

        formatted.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 5), "A tap opens the notes field")
        waitForValue("Picnic by the lake\nVisit the flea market\nBake bread", of: field, "The field holds the raw text")
        XCTAssertTrue(formatted.waitForNonExistence(timeout: 5), "The formatted notes give way to the field")

        // Leaving the field: the formatted notes are back.
        title.tap()
        XCTAssertTrue(formatted.waitForExistence(timeout: 5), "Leaving the field shows the formatted notes again")
        XCTAssertTrue(field.waitForNonExistence(timeout: 5))
    }

    @MainActor
    func testReviewAndCancelSuggestedSubtasks() {
        let app = openMilkInInbox()
        let suggest = element("task-detail-suggest-subtasks", in: app)
        XCTAssertTrue(scrollTo(suggest, in: app))
        suggest.tap()
        let add = element("subtask-suggestions-add", in: app)
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertFalse(add.isEnabled)
        let generate = element("subtask-suggestions-suggest", in: app)
        XCTAssertTrue(scrollTo(generate, in: app))
        generate.tap()
        let step = element("subtask-suggestions-step", in: app)
        XCTAssertTrue(step.waitForExistence(timeout: 10))
        let review = XCTAttachment(screenshot: app.screenshot())
        review.name = "Review suggested subtasks"
        review.lifetime = .keepAlways
        self.add(review)
        let cancel = element("subtask-suggestions-cancel", in: app)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        XCTAssertTrue(suggest.waitForExistence(timeout: 5))
        let child = NSPredicate(format: "identifier BEGINSWITH 'task-detail-subtask-'")
        XCTAssertFalse(app.descendants(matching: .any).matching(child).firstMatch.exists)
    }

    @MainActor
    func testAddSubtaskWithReturnInInbox() {
        let app = openMilkInInbox()
        let breadcrumb = element("task-detail-project", in: app)
        XCTAssertTrue(breadcrumb.waitForExistence(timeout: 5), "The Inbox breadcrumb is above the title")
        XCTAssertTrue(wait(for: breadcrumb, valueContaining: "Inbox"), "The breadcrumb names the Inbox")

        // Add subtask: Return adds it to the checklist and keeps the field for the next one.
        let addSubtask = element("task-detail-add-subtask", in: app)
        XCTAssertTrue(scrollTo(addSubtask, in: app), "The checklist offers Add subtask")
        addSubtask.tap()
        addSubtask.typeText("Oat milk\n")
        let added = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier BEGINSWITH 'task-detail-subtask-' AND label == 'Oat milk'")
        ).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5), "The subtask is in the checklist")
        let done = app.buttons["task-detail-end-editing"].firstMatch
        guard waitForStableControl(done, "Done settles above the keyboard", in: app) else { return }
        XCTAssertEqual(done.label, "Done")
        done.tap()
        waitUntil("Ending editing leaves the saved subtask in place", in: app) {
            !done.exists && added.exists
        }
    }

    @MainActor
    func testDeadlineCalendarWaitsForADayAfterChangingMonthAndYear() throws {
        let app = openMilkInInbox()
        add(["task-detail-add-deadline": "Deadline"], in: app)
        let cancel = app.buttons["deadline-cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        let show = app.buttons["DatePicker.Show"].firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 5))
        show.tap()
        let month = app.pickerWheels.element(boundBy: 0)
        XCTAssertTrue(month.waitForExistence(timeout: 5))
        let targetMonth = (month.value as? String) == "May" ? "June" : "May"
        let year = app.pickerWheels.element(boundBy: 1)
        let currentYear = try XCTUnwrap(year.value as? String)
        let nextYear = try XCTUnwrap(Int(currentYear)) + 1
        month.adjust(toPickerWheelValue: targetMonth)
        let hide = app.buttons["DatePicker.Hide"].firstMatch
        XCTAssertTrue(wait(for: hide, valueContaining: targetMonth), "Browsing months keeps the sheet open")
        year.adjust(toPickerWheelValue: String(nextYear))
        XCTAssertTrue(wait(for: hide, valueContaining: String(nextYear)), "Browsing years keeps the sheet open")
        hide.tap()
        let day = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "\(targetMonth) 12")).firstMatch
        XCTAssertTrue(scrollTo(day, in: app))
        day.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        let deadline = element("task-detail-deadline", in: app)
        XCTAssertTrue(wait(for: deadline, valueContaining: "12"))
        deadline.tap()
        XCTAssertTrue(wait(for: show, valueContaining: "\(targetMonth) \(nextYear)"))
        app.buttons["DatePicker.NextMonth"].firstMatch.tap()
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 5))
        deadline.tap()
        XCTAssertTrue(wait(for: show, valueContaining: "\(targetMonth) \(nextYear)"), "Cancel keeps the saved month")
    }

    @MainActor
    func testDeadlineUndoClearAndAddLabel() {
        let app = openMilkInInbox()

        // Deadline: + › Deadline opens the Deadline sheet; Tomorrow applies and closes it.
        // Check the transient subtitle and tap Undo while it names the change.
        // Redo then takes its place. Pick Tomorrow again to keep the deadline.
        let deadline = element("task-detail-deadline", in: app)
        XCTAssertFalse(deadline.exists, "No Deadline chip without a deadline")
        let tomorrow = element("deadline-choice-tomorrow", in: app)
        add(["task-detail-add-deadline": "Deadline"], in: app)
        XCTAssertTrue(tomorrow.waitForPresence(timeout: 5), "+ › Deadline opens the Deadline sheet")
        tomorrow.tap()
        let undo = app.buttons["undo-button"]
        let undoText = navigationBarText("Deadline changed", in: app)
        checkTransientUI(undo, "The deadline can be undone") {
            XCTAssertTrue(undoText.waitForExistence(timeout: 2), "The detail says what Undo undoes")
        }
        undo.tap()
        let redo = app.buttons["redo-button"]
        checkTransientUI(redo, "Redo replaces Undo after the deadline change is undone") {
            let confirmation = navigationBarText("Undid: Deadline changed", in: app)
            XCTAssertTrue(confirmation.waitForExistence(timeout: 5), "The detail confirms what was undone")
        }
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5), "The same change cannot be undone twice")
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5), "Picking a choice closes the sheet")
        XCTAssertTrue(deadline.waitForNonExistence(timeout: 5), "Undo removes the deadline again")

        add(["task-detail-add-deadline": "Deadline"], in: app)
        XCTAssertTrue(tomorrow.waitForPresence(timeout: 5), "The Deadline sheet opens again")
        tomorrow.tap()
        XCTAssertTrue(tomorrow.waitForNonExistence(timeout: 5), "Picking a choice closes the sheet")
        XCTAssertTrue(deadline.waitForExistence(timeout: 5), "The Deadline chip appears")
        XCTAssertTrue(wait(for: deadline, valueContaining: "Tomorrow"), "The Deadline chip shows the new day")

        // The chip's × clears the deadline.
        let clearDeadline = element("task-detail-clear-deadline", in: app)
        XCTAssertTrue(scrollTo(clearDeadline, in: app), "The Deadline chip has its ×")
        clearDeadline.tap()
        XCTAssertTrue(deadline.waitForNonExistence(timeout: 5), "× removes the deadline")

        // Labels: one chip per label; + › Labels adds one at once.
        let errands = element("task-detail-label-chip-fixture-en-label-errands", in: app)
        XCTAssertTrue(scrollTo(errands, in: app), "The task's label is a chip")
        XCTAssertTrue(wait(for: errands, valueContaining: "Errands"))
        add(["task-detail-add-labels": "Labels", "task-detail-label-fixture-en-label-phone": "Phone"], in: app)
        let phone = element("task-detail-label-chip-fixture-en-label-phone", in: app)
        XCTAssertTrue(phone.waitForExistence(timeout: 5), "The new label is a chip at once")
        XCTAssertTrue(errands.exists, "Both labels are shown")
    }

    /// Where (issue #93): the fixtures' invented address search sets the task's location,
    /// Open in Maps appears in the location chip's menu (it is not tapped: that would leave
    /// the app), then a location reminder is added for it. Fixture runs never reach a
    /// server.
    @MainActor
    func testWhereSetsALocationAndAddsAReminder() {
        let app = launch()
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()
        XCTAssertTrue(element("task-title-field", in: app).waitForExistence(timeout: 5))

        let whereChip = element("task-detail-where", in: app)
        XCTAssertFalse(whereChip.exists, "The task has no location yet")
        add(["task-detail-add-location": "Where"], in: app)
        let field = element("where-query", in: app)
        XCTAssertTrue(field.waitForPresence(timeout: 5), "+ › Where opens the location editor")
        field.tap()
        field.typeText("Post")
        let result = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "1 Example Street")).firstMatch
        XCTAssertTrue(result.waitForPresence(timeout: 5), "The address search lists the fixture's places")
        result.tap()
        if !whereChip.waitForExistence(timeout: 3) {
            // The editor was pushed: back to the detail.
            goBack(in: app)
        }
        XCTAssertTrue(scrollTo(whereChip, in: app), "The location is a chip")
        XCTAssertTrue(wait(for: whereChip, valueContaining: "Post office"), "The Where chip shows the place")
        whereChip.tap()
        let openInMaps = menuItem(["task-detail-open-in-maps": "Open in Maps"], in: app)
        XCTAssertTrue(openInMaps.waitForExistence(timeout: 5), "Open in Maps is offered for a place with a point")
        // Close the menu without leaving the app: a tap outside it.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).tap()

        add(["task-detail-add-reminder": "Reminder"], in: app)
        let arrive = element("location-reminder-arrive", in: app)
        XCTAssertTrue(arrive.waitForExistence(timeout: 5), "+ › Reminder opens the location reminders")
        let enabled = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isEnabled == true"), object: arrive)
        XCTAssertEqual(
            XCTWaiter.wait(for: [enabled], timeout: 5), .completed, "When I arrive is offered: the place has a point")
        XCTAssertTrue(scrollTo(arrive, in: app), "When I arrive is on screen")
        arrive.tap()
        let save = element("location-reminder-save", in: app)
        XCTAssertTrue(save.waitForExistence(timeout: 5), "When I arrive opens the reminder form")
        // Issue #395: the Radius row is one element whose value follows the chosen preset.
        let radius = element("location-reminder-radius-value", in: app)
        XCTAssertTrue(wait(for: radius, valueContaining: "150"), "The Radius row reads the default radius")
        let preset = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "300")).firstMatch
        guard bringWhole(preset, intoFormAround: radius, in: app) else { return }
        preset.tap()
        // Read the screen itself: a predicate expectation describes the element after each miss,
        // which once took the rest of its 12 s on a busy CI Mac, so it had read the value only once.
        waitForScreen("The Radius row reads the chosen preset", in: app, timeout: 12) { screen in
            (screen["location-reminder-radius-value"]?.value as? String)?.contains("300") == true
        }
        save.tap()
        let added = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "When I arrive at Post office")).firstMatch
        XCTAssertTrue(added.waitForExistence(timeout: 5), "The new reminder is listed")
    }

    @MainActor
    func testChipsAtLargestTextSizeHaveLabelsAndValues() {
        let app = launch(defaults: ["UIPreferredContentSizeCategoryName": "UICTContentSizeCategoryAccessibilityXXXL"])
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()
        XCTAssertTrue(element("task-title-field", in: app).waitForExistence(timeout: 5))

        // The Deadline sheet works at AX5: every choice is there and labelled.
        add(["task-detail-add-deadline": "Deadline"], in: app)
        for choice in ["today", "tomorrow", "nextWeek"] {
            let tile = element("deadline-choice-\(choice)", in: app)
            XCTAssertTrue(tile.waitForExistence(timeout: 5), "\(choice) is in the Deadline sheet at AX5")
            XCTAssertFalse(tile.label.isEmpty, "\(choice) is labelled")
        }
        element("deadline-choice-tomorrow", in: app).tap()

        // Every chip, the breadcrumb and + are reachable and read as "<property>, <value>".
        for (identifier, label) in [
            ("task-detail-project", "Project"), ("task-detail-deadline", "Deadline"),
            ("task-detail-label-chip-fixture-en-label-errands", "Labels"), ("task-detail-add-property", "Add"),
        ] {
            let item = element(identifier, in: app)
            XCTAssertTrue(scrollTo(item, in: app), "\(label) is reachable at AX5")
            XCTAssertTrue(item.label.contains(label), "\(identifier) is labelled: \(item.label)")
            if identifier != "task-detail-add-property" {
                XCTAssertFalse((item.value as? String ?? "").isEmpty, "\(identifier) has a value")
            }
        }

        // The checklist's Add subtask field, below the chips, is reachable and named.
        let addSubtask = element("task-detail-add-subtask", in: app)
        XCTAssertTrue(scrollTo(addSubtask, in: app), "Add subtask is reachable at AX5")
        XCTAssertTrue(
            addSubtask.label.contains("Add subtask") || (addSubtask.placeholderValue ?? "").contains("Add subtask"))
    }

    // MARK: - Helpers

    @MainActor
    private func openMilkInInbox() -> XCUIApplication {
        let app = launch()
        tab("Inbox", in: app).tap()
        let row = element("task-row-fixture-en-buy-milk", in: app)
        XCTAssertTrue(row.waitForPresence(timeout: 10))
        row.tap()
        XCTAssertTrue(element("task-title-field", in: app).waitForExistence(timeout: 5))
        return app
    }

    /// English fixture data on Today.
    @MainActor
    private func launch(defaults: KeyValuePairs<String, String> = [:]) -> XCUIApplication {
        .launchWithFixtures(defaults: defaults)
    }

    @MainActor
    private func element(_ identifier: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: identifier).firstMatch
    }

    /// Text in a navigation bar, such as the detail's subtitle while Undo is offered.
    /// Matched by label or value, because how the bar exposes its subtitle is the
    /// system's choice.
    @MainActor
    private func navigationBarText(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.navigationBars.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", text, text)).firstMatch
    }

    /// A tab bar item; falls back to any button with the name.
    @MainActor
    private func tab(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let tab = app.tabBars.buttons[name]
        if tab.waitForExistence(timeout: 5) { return tab }
        return app.buttons[name].firstMatch
    }

    /// Opens the + chip and goes down `path`: each step a menu item, by its identifier
    /// (empty for none) or else its name.
    @MainActor
    private func add(_ path: KeyValuePairs<String, String>, in app: XCUIApplication) {
        let plus = element("task-detail-add-property", in: app)
        XCTAssertTrue(scrollTo(plus, in: app), "The + chip is reachable")
        // Tapped near its leading edge, on the chip: when + is the row's only control (a
        // task with nothing set), the form's cell stands for it at the row's full width,
        // and a tap at the cell's middle lands beside the chip.
        plus.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5)).withOffset(CGVector(dx: 44, dy: 0)).tap()
        for (identifier, name) in path {
            let item = menuItem([identifier: name], in: app)
            XCTAssertTrue(item.waitForPresence(timeout: 5), "The menu offers \(name)")
            item.tap()
        }
    }

    /// A menu item: by its identifier where the system keeps it, else by its name in the
    /// open menu.
    @MainActor
    private func menuItem(_ item: KeyValuePairs<String, String>, in app: XCUIApplication) -> XCUIElement {
        let (identifier, name) = item[item.startIndex]
        if !identifier.isEmpty {
            let byIdentifier = element(identifier, in: app)
            if byIdentifier.waitForExistence(timeout: 2) { return byIdentifier }
        }
        let inMenu = app.collectionViews.buttons[name].firstMatch
        if inMenu.waitForExistence(timeout: 2) { return inMenu }
        let byButton = app.buttons[name].firstMatch
        return byButton.exists ? byButton : app.menuItems[name].firstMatch
    }

    /// Swipes the detail up (or, `upward: false`, down) until `element` is on screen.
    @MainActor
    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication, upward: Bool = true) -> Bool {
        for _ in 0..<8 {
            if element.waitForExistence(timeout: 1), element.isHittable { return true }
            if upward { app.swipeUp() } else { app.swipeDown() }
        }
        return element.exists && element.isHittable
    }

    /// Pulls the sheet up at `row`, a row of its form, when the form cuts `control` off, and waits
    /// until all of `control` is inside the form and stands still.
    ///
    /// The reminder form opens at half height, where the sheet's lower edge cuts the radius presets
    /// off. XCUITest calls a preset hittable all the same and taps the corner that shows, one pixel
    /// above the edge. On a starved simulator such taps reach the presets without choosing one.
    @MainActor
    private func bringWhole(
        _ control: XCUIElement, intoFormAround row: XCUIElement, in app: XCUIApplication,
        file: StaticString = #filePath, line: UInt = #line
    ) -> Bool {
        let form = app.collectionViews.containing(.any, identifier: row.identifier).firstMatch
        if !form.frame.contains(control.frame) {
            // Slowly and holding at the end, so the form does not scroll on once the sheet is up.
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let end = start.withOffset(CGVector(dx: 0, dy: -300))
            start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        var previous: CGRect?
        return waitUntil("The whole control is inside the form and stands still", in: app, file: file, line: line) {
            let frame = control.frame
            defer { previous = frame }
            return frame == previous && form.frame.contains(frame) && control.isHittable
        }
    }

    @MainActor
    private func wait(for element: XCUIElement, valueContaining text: String, timeout: TimeInterval = 12) -> Bool {
        let predicate = NSPredicate(format: "value CONTAINS %@", text)
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        return XCTWaiter.wait(for: [expectation], timeout: timeout) == .completed
    }
}
#endif
