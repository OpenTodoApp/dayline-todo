// Snapshot tests of the app's own screens (issue #252): the Quick Add sheet (also with an
// empty title, issue #310), "Sign in again" above the Inbox (issue #311), the When
// picker (also after a changed time, with Done, issue #307), the task detail (also with a
// location and Open in Maps, and its comments section, issue #159) and its Deadline sheet,
// the Where editor, the location reminders and a new reminder's form (issues #93 and
// #307), Settings and its Today & Upcoming page (issue #148; its Calendar Events section,
// on and with calendar access off, and its Calendars page, issue #322), the switches of
// the team notifications (issue #159), Projects (also in the second of two workspaces,
// issue #196), Upcoming with its week strip, Today and Upcoming with invented calendar
// events (issue #322), the teams' screens (issue #159: shared projects, the viewer note,
// assignees, Assigned to me and the member picker), the project editor, the Sections
// editor (issue #320), Add to Note and a task whose note is a document (issue #321), a
// refused change with Keep Server's Version (issue #299), and the iPhone Duo screens
// (issues #291 and #314; the sidebar with shared projects, #334), each in light, dark and
// at the largest accessibility text size (AX5). The
// design-system snapshot tests (Packages/OpenTodoKit/Tests/OpenTodoDesignSystemTests)
// cover the components; these cover how the screens put them together, which the UI tests
// at AX5 cannot see (clipped or overlapping text).
//
// The bundle is hosted by the app, so `@testable import OpenTodo` reaches the screens, and
// each screen is drawn in a real window of the app's scene (`drawHierarchy`), Liquid
// Glass included: the package's offscreen renderer records glass as transparent
// (docs/workflow.md, "Snapshot tests"). Sheets are presented as sheets, with the
// detents the app gives them; the other screens sit in a navigation stack.
//
// Fixture data only (`Fixtures.sample` at `Fixtures.referenceDate`), on a
// `FixtureRepository` and `TaskLists` with that clock; the screens' own clocks are fixed
// with `EnvironmentValues.fixedNow`, and Quick Add, the project editor and Add to Note do
// not focus their text field (`quickAddFocusesTitle`, `sheetFocusesField`), so no
// keyboard or insertion point appears.
//
// The language is the test run's: CI runs the bundle twice, with `-testLanguage en
// -testRegion en_US` and `-testLanguage de -testRegion de_DE`, so every string, the ones a
// model formats included, is in that language. Images are named after the test, the
// variant and the language, for example `quickAddSheet-_.ax5-de.png`, in
// Tests/__Snapshots__/ScreenSnapshotTests/ (outside the synchronized test folder, so they
// are not copied into the bundle). Cases that show a filed layout bug have no reference
// (`KnownLayoutIssue`). Pinned simulator and recording rules as for the design-system
// snapshots: iPhone 17, iOS 27.0 (docs/workflow.md, "Snapshot tests").
//
// iPhone Duo (issue #291): the main screens, the task detail, Quick Add with a typed
// title, Settings and one of its pages, and sign-in, each on the folded (cover, 466 × 678
// pt) and the open (inner, 951 × 669 pt) display, in light and dark (`…OnDuo`, named
// `<test>-_.duo-folded-dark-en.png`). The window takes the display's size and size
// classes; the system's vertical bars of the folded Duo need the device and are not in
// these images (the top bar is drawn as on an iPhone).

#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import SnapshotTesting
import SwiftUI
import Testing
import UIKit
@testable import OpenTodo

@MainActor
@Suite("Screen snapshots", .serialized)
struct ScreenSnapshotTests {
    // MARK: Sheets

    @Test("Quick Add sheet", arguments: ScreenVariant.allCases)
    func quickAddSheet(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let model = QuickAddModel(
            repository: fixture.repository, projects: fixture.lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: fixture.calendar, now: { Fixtures.referenceDate })
        model.present(in: .today)
        // The longest title of the fixtures, with a priority: the chips wrap below it. At
        // AX5 that title alone fills the sheet, so a short one shows the chips there.
        model.title = fixture.task(variant == .ax5 ? .expenseReport : .longTitle).title
        model.priority = 1
        try await snapshot(SheetHost { QuickAddView(model: model, style: .sheet) }, fixture, variant)
    }

    /// An empty title: the "New task" placeholder where the text view draws its first
    /// character, at the top of the title line also at AX5 (issue #310).
    @Test("Quick Add sheet with an empty title", arguments: ScreenVariant.allCases)
    func quickAddSheetEmpty(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let model = QuickAddModel(
            repository: fixture.repository, projects: fixture.lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: fixture.calendar, now: { Fixtures.referenceDate })
        model.present(in: .inbox)
        try await snapshot(SheetHost { QuickAddView(model: model, style: .sheet) }, fixture, variant)
    }

    @Test("Unencrypted local server at sign-in", arguments: ScreenVariant.allCases)
    func localHTTPWarning(_ variant: ScreenVariant) async throws {
        let model = SignInModel(service: FakeSignInService(scenario: .offline), defaultServer: "http://localhost:8080")
        try await snapshot(
            SignInFlowView(model: model).environment(\.signInFocusesFields, false),
            ScreenFixture(), variant)
    }

    /// After a sign-out the sign-in flow offers what the first run's welcome did: the demo
    /// data and the privacy policy, below the server (audit I-6).
    @Test("Sign-in after a sign-out, with the demo data and the privacy policy", arguments: ScreenVariant.allCases)
    func signInAfterSignOut(_ variant: ScreenVariant) async throws {
        let model = SignInModel(service: FakeSignInService(scenario: .offline))
        let alternatives = SignInAlternatives(privacyPolicy: PrivacyPolicy.url, tryDemo: {})
        try await snapshot(
            SignInFlowView(model: model, alternatives: alternatives).environment(\.signInFocusesFields, false),
            ScreenFixture(), variant)
    }

    /// The hint of a browser sign-in that has waited 20 seconds (issue #419), as the
    /// first sign-in shows it: how to reload the browser page, and the one-time code in
    /// the app as the other way.
    @Test("Reload hint of a waiting browser sign-in", arguments: ScreenVariant.allCases)
    func browserLoginReloadHint(_ variant: ScreenVariant) async throws {
        try await snapshot(
            Form {
                Section {
                    BrowserLoginReloadHint(mentionsEmailCode: true)
                }
            }, ScreenFixture(), variant, staticLayout: true)
    }

    /// Signed in, but the Cloudflare Access session has ended: "Sign in again" is the
    /// Inbox's first section, below the title and above the rows (issue #311).
    @Test("Sign in again above a list", arguments: ScreenVariant.allCases)
    func signInAgain(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let gate = SignInGateModel.fake(scenario: .signInAgainAccessDenied, account: .placeholder)
        try await snapshot(
            NavigationStack {
                InboxScreen(lists: fixture.lists, scrollAnchor: .constant(nil))
            }
            .environment(gate), fixture, variant)
    }

    @Test("When picker", arguments: ScreenVariant.allCases)
    func whenPicker(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // Due today at 18:00: the time row is on.
        let task = fixture.task(.longTitle)
        try await snapshot(
            SheetHost {
                WhenPickerView(mode: .tasks([task]), style: .sheet) { _, _ in } onCancel: {}
                    .whenSheetPresentation()
            }, fixture, variant, redrawsUntilStable: true)
    }

    /// The end of the When picker at the largest text size (issue #3): the time switch, the
    /// time with its label, and the note on Someday, none of them cut.
    @Test("When picker's time and note at the largest text size", arguments: [ScreenVariant.ax5])
    func whenPickerEnd(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // Due today at 18:00: the time row is on.
        let task = fixture.task(.longTitle)
        try await snapshot(
            SheetHost {
                WhenPickerView(mode: .tasks([task]), style: .sheet) { _, _ in } onCancel: {}
                    .defaultScrollAnchor(.bottom)
                    .whenSheetPresentation()
            }, fixture, variant, redrawsUntilStable: true)
    }

    /// The When picker after the time was changed: Done (✓), the confirming bar button,
    /// is shown with its contrasting original symbol (issue #307).
    @Test("When picker with a changed time", arguments: ScreenVariant.withContrast)
    func whenPickerChangedTime(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // Due today at 18:00, changed to 20:30.
        let task = fixture.task(.longTitle)
        try await snapshot(
            SheetHost {
                WhenPickerView(mode: .tasks([task]), style: .sheet) { _, _ in } onCancel: {}
                    .environment(\.whenPickerChangedTime, WallTime(hour: 20, minute: 30))
                    .whenSheetPresentation()
            }, fixture, variant, redrawsUntilStable: true)
    }

    /// A new location reminder's form with its enabled Add symbol (issue #307).
    @Test("Location reminder form", arguments: ScreenVariant.allCases)
    func locationReminderForm(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            SheetHost {
                LocationReminderForm(
                    request: LocationReminderFormRequest(reminderID: nil, draft: LocationReminderDraft(kind: .arrive)),
                    placeName: nil
                ) { _ in }
            }, fixture, variant)
    }

    @Test("Edit a location reminder on the open Duo", arguments: ScreenVariant.appearances)
    func locationReminderSaveOnDuo(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            SheetHost {
                LocationReminderForm(
                    request: LocationReminderFormRequest(
                        reminderID: ReminderID("fixture-edit"), draft: LocationReminderDraft(kind: .leave)),
                    placeName: nil
                ) { _ in }
            }, fixture, variant, on: .duoOpen)
    }

    @Test("Custom repeat with Done enabled", arguments: ScreenVariant.appearances)
    func customRepeatConfirmation(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            SheetHost {
                RepeatCustomEditor(initial: "every day", onDone: { _ in }, onCancel: {})
            }, fixture, variant)
    }

    /// The list to check before anything is added (issue #11): a day and a project read from the
    /// note, and a task that isn't wanted.
    @Test("Ramble's tasks with Add enabled", arguments: ScreenVariant.appearances)
    func rambleConfirmation(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let model = fixture.lists.rambleModel(speech: .unavailable, proposer: .linesOnly) { true }
        model.typeInstead()
        model.transcript =
            fixture.language == .german
            ? "Morgen um 15 Uhr die Werkstatt anrufen\nBlumen gießen\nSteuerbescheid prüfen"
            : "Call the garage tomorrow at 3pm\nWater the plants\nCheck the tax assessment"
        await model.propose()?.value
        let last = try #require(model.proposals.last)
        model.setSelected(false, of: last.id)
        try #require(model.canSave)
        try await snapshot(SheetHost { RambleSheet(model: model) }, fixture, variant)
    }

    @Test("Deadline sheet", arguments: ScreenVariant.allCases)
    func deadlineSheet(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // Deadline today: No Deadline is offered.
        let task = fixture.task(.returnContract)
        try await snapshot(
            SheetHost {
                TaskDetailDeadlineSheet(deadline: task.deadline) { _ in } onCancel: {}
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }, fixture, variant)
    }

    @Test("Settings", arguments: ScreenVariant.allCases)
    func settings(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            SheetHost {
                SettingsSheet(account: .placeholder, status: fixture.lists.status, onSignOut: {})
            }, fixture, variant)
    }

    @Test("Settings: Quick Add", arguments: ScreenVariant.allCases)
    func settingsQuickAdd(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let context = SettingsContext(
            account: .placeholder, accountStatus: nil, status: fixture.lists.status,
            model: SettingsModel(repository: fixture.repository, platform: .iPhone))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try await snapshot(
            SheetHost {
                NavigationStack {
                    Form { SettingsPageContent(page: .quickAdd, context: context) }
                        .navigationTitle(SettingsPage.quickAdd.title)
                        .navigationBarTitleDisplayMode(.inline)
                }
                .defaultAppStorage(defaults)
            }, fixture, variant)
    }

    @Test("Refused change: Keep Server's Version", arguments: ScreenVariant.allCases)
    func refusedChangeSheet(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // Issue #299: the server refused a new title, a deadline and a priority.
        let detail = try await fixture.refusedDetail()
        await detail.showRefusedChange(calendar: fixture.calendar)
        let change = try #require(detail.refusedChange)
        let presentation = RefusedChangePresentation(
            items: change.items, reason: change.reason, now: Fixtures.referenceDate, calendar: fixture.calendar,
            locale: .current)
        try await snapshot(
            SheetHost {
                RefusedChangeSheet(presentation: presentation, onKeep: {}, onCancel: {})
            }, fixture, variant)
    }

    /// The Today & Upcoming page, as the Settings sheet pushes it: the inline Weekend picker
    /// (design review S-3), the account's "Complete subtasks with parent" switch (issue
    /// #148), on as in the web app, and below them Calendar Events (issue #322).
    @Test("Settings: Today & Upcoming", arguments: ScreenVariant.allCases)
    func settingsTodayUpcoming(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let events = await calendarEvents(fixture)
        try await snapshot(planningPage(fixture, events: events), fixture, variant)
    }

    /// Settings › Today & Upcoming › Calendar Events turned on: three of the four invented
    /// calendars shown, and what the setting does (issue #322).
    @Test("Settings: Calendar Events", arguments: ScreenVariant.allCases)
    func settingsCalendarEvents(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let events = await calendarEvents(fixture)
        try await snapshot(calendarEventsSection(events), fixture, variant)
    }

    /// Calendar Events turned on, but calendar access is off in the system Settings: the
    /// footer says so, and Open Settings leads there (issue #322).
    @Test("Settings: calendar access off", arguments: ScreenVariant.allCases)
    func settingsCalendarAccessOff(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let events = await calendarEvents(fixture, access: .denied)
        try await snapshot(calendarEventsSection(events), fixture, variant)
    }

    /// Settings › Today & Upcoming › Calendars: the invented calendars by account, one turned
    /// off (issue #322).
    @Test("Settings: Calendars", arguments: ScreenVariant.allCases)
    func settingsCalendars(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let events = await calendarEvents(fixture)
        try await snapshot(
            SheetHost {
                NavigationStack {
                    CalendarEventsCalendarsPage(model: events)
                }
            }, fixture, variant)
    }

    @Test("Trash", arguments: ScreenVariant.allCases)
    func trash(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let deletedAt = Fixtures.referenceDate
        let home = try #require(fixture.dataset.projects.first { $0.id == Fixtures.SampleProject.home.id(fixture.language) })
        let task = fixture.task(variant == .ax5 ? .buyMilk : .longTitle)
        let items = [
            TrashItem(id: .task(task.id), title: task.title, projectName: home.name, deletedAt: deletedAt, canRestore: true),
            TrashItem(id: .project(home.id), title: home.name, deletedAt: deletedAt, canRestore: true),
        ]
        try await snapshot(
            NavigationStack {
                TrashList(items: items) { _ in }
                    .navigationTitle(TrashScreen.title)
            }, fixture, variant)
    }

    /// Editing a project (issue #320): its name and the palette, its colour checked.
    @Test("Project editor", arguments: ScreenVariant.allCases)
    func projectEditor(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let project = try #require(
            fixture.dataset.projects.first { $0.id == Fixtures.SampleProject.home.id(fixture.language) })
        try await snapshot(
            SheetHost {
                StructureEditorSheet(route: .editProject(project), structure: fixture.lists.structure)
            }, fixture, variant)
    }

    @Test("Enabled project Save and selected white swatch", arguments: ScreenVariant.withContrast)
    func projectEditorLightSwatches(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let project = try #require(fixture.dataset.projects.first)
        var white = project
        white.color = "#FFFFFF"
        try await snapshot(
            SheetHost {
                StructureEditorSheet(route: .editProject(white), structure: fixture.lists.structure)
            }, fixture, variant)
    }

    @Test("Label editor with a selected yellow swatch", arguments: ScreenVariant.withContrast)
    func labelEditorYellowSwatch(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        var label = try #require(fixture.dataset.labels.first)
        label.color = "#EAB308"
        try await snapshot(
            SheetHost {
                StructureEditorSheet(route: .editLabel(label), structure: fixture.lists.structure)
            }, fixture, variant)
    }

    /// Work's sections (issue #320): Meetings and Planning, to rename, delete and drag.
    @Test("Sections editor", arguments: ScreenVariant.allCases)
    func sectionsEditor(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let project = try #require(
            fixture.dataset.projects.first { $0.id == Fixtures.SampleProject.work.id(fixture.language) })
        try await snapshot(
            SheetHost {
                SectionsEditorSheet(project: project, lists: fixture.lists)
            }, fixture, variant)
    }

    /// Add to Note (issue #321), before anything is typed.
    @Test("Add to Note", arguments: ScreenVariant.allCases)
    func addToNote(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let task = fixture.task(.weekendIdeas)
        try await snapshot(
            SheetHost {
                AddToNoteSheet(model: fixture.lists.noteAppendsModel(task.id))
            }, fixture, variant)
    }

    @Test("Settings › Notifications › Shared Tasks", arguments: ScreenVariant.allCases)
    func teamNotificationSettings(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // The team notification switches (issue #159): Assigned to me on, the others off
        // (their default), with notifications allowed.
        let settings = TeamNotificationSettingsModel(
            store: InMemoryTeamNotificationStore(TeamNotificationPreferences(assignedToMe: true)),
            center: AllowedNotificationCenter())
        try await snapshot(
            NavigationStack {
                Form {
                    TeamNotificationSettingsSection(settings: settings)
                }
            }, fixture, variant)
    }

    // MARK: Screens

    /// A note that became a document in the web app (issue #321): read-only, with a text
    /// added on this device that is not synced yet, and Add to Note….
    @Test("Task detail with a note document", arguments: ScreenVariant.allCases)
    func taskDetailNoteDocument(_ variant: ScreenVariant) async throws {
        // A one-line title of its own, one word at AX5 (``DetailTitle``, issue #340).
        let fixture = ScreenFixture(titles: [variant == .ax5 ? .weekend : .weekendIdeas]) { data in
            guard let index = data.tasks.firstIndex(where: { $0.id.rawValue.hasSuffix("weekend-ideas") }) else { return }
            data.tasks[index].serverFacts.hasNoteDocument = true
        }
        let task = fixture.task(.weekendIdeas)
        let text = fixture.language == .german ? "Nach dem Bauernmarkt fragen" : "Ask about the farmers' market"
        try await fixture.repository.appendToNote(task.id, text: text, appendID: "snapshot-append")
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }, fixture, variant)
    }

    /// Notes with a heading, bold text, a link, a list and a checklist are shown formatted
    /// while they are not being edited (issue #391).
    @Test("Task detail with formatted notes", arguments: ScreenVariant.allCases)
    func taskDetailFormattedNotes(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture(titles: [variant == .ax5 ? .weekend : .weekendIdeas]) { data in
            guard let index = data.tasks.firstIndex(where: { $0.id.rawValue.hasSuffix("weekend-ideas") }) else { return }
            let german = data.tasks[index].notes?.hasPrefix("Picknick") == true
            data.tasks[index].notes =
                german
                ? "# Samstag\n\n**Picknick** am See, [Anfahrt](https://example.com/see)\n\n- Flohmarkt besuchen\n- [x] Brot backen\n- [ ] Decke einpacken"
                : "# Saturday\n\n**Picnic** by the lake, [directions](https://example.com/lake)\n\n- Visit the flea market\n- [x] Bake bread\n- [ ] Pack the blanket"
        }
        let task = fixture.task(.weekendIdeas)
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }, fixture, variant)
    }

    /// An end-to-end encrypted title and note show placeholders, never the stored values
    /// (issue #401).
    @Test("Task detail with an encrypted title and note", arguments: ScreenVariant.allCases)
    func taskDetailEncrypted(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture { data in
            guard let index = data.tasks.firstIndex(where: { $0.id.rawValue.hasSuffix("weekend-ideas") }) else { return }
            data.tasks[index].title = "enc:v1:c3ludGhldGljLXRpdGxl"
            data.tasks[index].notes = "enc:v1:c3ludGhldGljLW5vdGVz"
        }
        let task = fixture.task(.weekendIdeas)
        #expect(task.isTitleEncrypted && task.areNotesEncrypted)
        // The comments section looks up the task independently. Until it arrives the
        // composer is still visible instead of the reason comments are unavailable.
        // At AX5 the comments are below the viewport, so the form never loads that section.
        let comments = SnapshotComments()
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }.environment(\.snapshotComments, comments), fixture, variant,
            presentedContentReady: { variant == .ax5 || comments.model?.task?.id == task.id })
    }

    @Test("Task detail", arguments: ScreenVariant.allCases)
    func taskDetail(_ variant: ScreenVariant) async throws {
        // A task in a project, due today at 18:00, with a subtask: the breadcrumb and the
        // chips (issue #318). At AX5 another task shows its chips: due in two days, its
        // deadline passed yesterday, in a project. Each with a one-line title of its own
        // (``DetailTitle``, issue #340).
        let fixture = ScreenFixture(titles: [variant == .ax5 ? .gym : .basement])
        let task = fixture.task(variant == .ax5 ? .cancelMembership : .longTitle)
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }, fixture, variant)
    }

    /// The chip the detail offers below the title after a date or time was typed into it
    /// (issue #350): "Set When: Fri, 14:00?" with its ×. The chip under a stand-in for
    /// the title: the screen makes its own model, whose title a test cannot type into.
    @Test("Task detail's When suggestion", arguments: ScreenVariant.allCases)
    func taskDetailWhenSuggestion(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let task = fixture.task(.buyMilk)
        let model = fixture.lists.detailModel(task.id, initialTask: task)
        model.titleDraft = task.title + (fixture.language == .german ? " Freitag 14 Uhr" : " Friday 2pm")
        #expect(model.whenSuggestion(calendar: fixture.calendar) != nil, "The typed date is offered")
        try await snapshot(
            NavigationStack {
                Form {
                    Section {
                        Text(verbatim: model.titleDraft)
                            .font(.title3.weight(.semibold))
                        TaskDetailWhenSuggestionChip(model: model)
                    }
                    .listRowSeparator(.hidden)
                }
            }, fixture, variant)
    }

    @Test("Task detail with a refused change", arguments: ScreenVariant.allCases)
    func taskDetailRefused(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // Issue #299: "Change refused" with why and "Keep Server's Version…". The title is
        // the server's, "Buy milk": one line also at AX5 (issue #340, ``DetailTitle``).
        let detail = try await fixture.refusedDetail()
        let task = try #require(detail.task)
        // A new detail would load its labels again after the first layout. Draw the
        // model we wait for, including the Errands chip on Buy milk.
        let continuity = TaskDetailContinuity()
        continuity.opened(task.id, model: detail)
        let observing = Task { await detail.run() }
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task, continuity: continuity)
            }, fixture, variant,
            when: {
                detail.canKeepServerVersion && detail.labelOptions.contains { $0.id == Fixtures.errandsLabel(fixture.language) }
            })
    }

    @Test("Task detail with a location", arguments: ScreenVariant.allCases)
    func taskDetailWithLocation(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture(titles: [variant == .ax5 ? .library : .libraryBooks])
        // The library books: a typed location with a point (its chip's menu has Open in
        // Maps, issue #93), and a leave reminder, each a chip (issue #318).
        let task = fixture.task(.libraryBooks)
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }, fixture, variant)
    }

    @Test("Task detail's comments", arguments: ScreenVariant.allCases)
    func taskDetailComments(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // The expense report's thread (issue #159), as the detail's form shows it below the
        // rows: a teammate's question with the user's reply, a deleted comment kept by its
        // reply, the user's edited comment, and the field for a new one. The section in a form
        // of its own: in the whole detail it is below the screen's end (the first recording
        // showed only its header; scrolling the form to its end did not take).
        let task = fixture.task(.expenseReport)
        try await snapshot(
            NavigationStack {
                Form {
                    TaskCommentsSection(lists: fixture.lists, taskID: task.id, accountID: Fixtures.sampleAccountID)
                }
            }, fixture, variant)
    }

    @Test("Where editor with search results", arguments: ScreenVariant.allCases)
    func whereEditor(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        await fixture.fixtures.setPlaceSearchCatalog(Fixtures.placeSearchCatalog(fixture.language))
        // A task without a location; "Post" offers itself as a name and finds two of the
        // invented places.
        let task = fixture.task(.buyMilk)
        let detail = fixture.lists.detailModel(task.id, initialTask: task)
        let editor = LocationEditorModel(
            repository: fixture.repository, language: fixture.language.rawValue, delay: .zero, sleep: { _ in })
        editor.query = "Post"
        await editor.waitForSearch()
        // Search results and saved places arrive on separate streams. Prime the latter
        // before SwiftUI lays out the form, then hand observation back to WhereEditor.
        let observing = Task { await editor.run() }
        defer { observing.cancel() }
        let deadline = ContinuousClock.now + .seconds(30)
        while editor.savedPlaces.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!editor.savedPlaces.isEmpty, "Missing saved location for Post")
        observing.cancel()
        await observing.value
        try await snapshot(
            NavigationStack {
                WhereEditor(current: TaskDetailWhere.none, actions: WhereActions(model: detail), editor: editor) {}
            }, fixture, variant)
    }

    @Test("Location reminders", arguments: ScreenVariant.allCases)
    func locationReminders(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        // The library books: a typed location with a point and a leave reminder (300 m);
        // an arrive reminder with the default radius (150 m) is added.
        let task = fixture.task(.libraryBooks)
        _ = try await fixture.repository.perform(
            .addLocationReminder(
                to: task, kind: .arrive, radiusMeters: Reminder.defaultRadius,
                reminderID: ReminderID("snapshot-library-arrive"), at: Fixtures.referenceDate))
        let detail = fixture.lists.detailModel(task.id, initialTask: task)
        let observing = Task { await detail.run() }
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                TaskDetailRemindersScreen(model: detail)
            }, fixture, variant, when: { detail.reminders.count == 2 })
    }

    @Test("Projects", arguments: ScreenVariant.allCases)
    func projects(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                ProjectsScreen(lists: fixture.lists, scrollAnchor: .constant(nil), model: overview)
            }, fixture, variant, when: { overview.hasLoadedEverything })
    }

    @Test("Projects with an archived project", arguments: ScreenVariant.appearances)
    func projectsWithArchivedProject(_ variant: ScreenVariant) async throws {
        // Garden is archived (issue #418): it is not among the projects, and the Archived
        // row below the labels, closed, counts it.
        let fixture = ScreenFixture { data in
            let garden = Fixtures.SampleProject.garden.id(FixtureScenario.uiLanguage)
            guard let index = data.projects.firstIndex(where: { $0.id == garden }) else { return }
            data.projects[index].isArchived = true
        }
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                ProjectsScreen(lists: fixture.lists, scrollAnchor: .constant(nil), model: overview)
            }, fixture, variant, when: { overview.hasLoadedEverything && !overview.archivedItems.isEmpty })
    }

    /// Right to left (audit H-15): the chevrons of Home's sub-projects (open) and of the
    /// Archived row (closed) mirror, so the closed one points to the trailing edge, the left.
    @Test("Projects right to left", arguments: [ScreenVariant.light])
    func projectsRightToLeft(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture { data in
            let garden = Fixtures.SampleProject.garden.id(FixtureScenario.uiLanguage)
            guard let index = data.projects.firstIndex(where: { $0.id == garden }) else { return }
            data.projects[index].isArchived = true
        }
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                ProjectsScreen(lists: fixture.lists, scrollAnchor: .constant(nil), model: overview)
            }
            .environment(\.layoutDirection, .rightToLeft),
            fixture, variant, when: { overview.hasLoadedEverything && !overview.archivedItems.isEmpty })
    }

    @Test("Projects in the second of two workspaces", arguments: ScreenVariant.allCases)
    func projectsInWorkspace(_ variant: ScreenVariant) async throws {
        // Team chosen (issue #196): its Work project only, no labels (they are Personal's).
        // The account menu switches workspaces, so nothing here does.
        let fixture = ScreenFixture(workspaces: true)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                ProjectsScreen(lists: lists, scrollAnchor: .constant(nil), model: overview)
            }, fixture, variant, when: { overview.hasLoadedEverything && lists.workspaces.isVisible })
    }

    @Test("Upcoming with the week strip", arguments: ScreenVariant.allCases)
    func upcoming(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            NavigationStack {
                UpcomingScreen(lists: fixture.lists, scrollAnchor: .constant(nil))
            }, fixture, variant)
    }

    @Test("iPhone batch selection toolbar", arguments: ScreenVariant.allCases)
    func phoneSelectionToolbar(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let ids = [Fixtures.SampleTask.buyMilk, .weekendIdeas, .printPhotos].map { $0.id(fixture.language) }
        let tasks = fixture.dataset.tasks.filter { ids.contains($0.id) }
        let selection = BulkSelection(Set(ids), in: tasks)
        try await snapshot(
            NavigationStack {
                List(tasks) { task in
                    TaskRow(task: task, now: Fixtures.referenceDate, selectionMark: true, onToggleCompletion: {})
                }
                .listStyle(.plain)
                .navigationTitle(Text("Inbox"))
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    PhoneSelectionToolbar(count: selection.count, commands: selection.commands, onDone: {}) { _ in }
                }
            }, fixture, variant, staticLayout: true)
    }

    /// Today with the invented calendar events above its tasks: an all-day event, then
    /// the timed ones by time; the turned-off calendar's holiday is not listed (issue #322).
    @Test("Today with calendar events", arguments: ScreenVariant.allCases)
    func todayWithCalendarEvents(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let events = await calendarEvents(fixture)
        try await snapshot(
            NavigationStack {
                TodayScreen(lists: fixture.lists, scrollAnchor: .constant(nil))
                    .environment(\.calendarEvents, events)
            }, fixture, variant)
    }

    /// Today's header on the day with the longest date, Thursday 24 September (issue #409):
    /// in full at the default text size ("Donnerstag, 24. September"), with the weekday and
    /// month abbreviated at the largest one ("Do., 24. Sept.", "Thu, Sep 24"), where the
    /// full date lost part of the month.
    @Test("Today's header date on a long day", arguments: [ScreenVariant.light, .ax5])
    func todayHeaderLongDate(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture { $0.tasks.removeAll() }
        let day = DateComponents(year: 2026, month: 9, day: 24, hour: 11)
        let date = try #require(fixture.calendar.date(from: day))
        try await snapshot(
            NavigationStack {
                TodayScreen(lists: fixture.lists, scrollAnchor: .constant(nil))
                    .environment(\.fixedNow, date)
            }, fixture, variant, when: { fixture.lists.today.hasLoaded })
    }

    /// Upcoming with the invented calendar events above each day's tasks: tomorrow's call
    /// set up in New York's zone, the night train on both of its days, the three-day trip
    /// (issue #322).
    @Test("Upcoming with calendar events", arguments: ScreenVariant.allCases)
    func upcomingWithCalendarEvents(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let events = await calendarEvents(fixture)
        try await snapshot(
            NavigationStack {
                UpcomingScreen(lists: fixture.lists, scrollAnchor: .constant(nil))
                    .environment(\.calendarEvents, events)
            }, fixture, variant)
    }

    // MARK: Today widget (issue #392)

    // The Today widget's content with more tasks than fit, at the widget sizes of the
    // pinned iPhone 17 (170 × 170, 364 × 170 and 364 × 382 pt, 16 pt margins), clipped as
    // the system clips a widget: the header and "N more" must be whole in every image, at
    // the largest text size too, where few rows fit or none. The extension's completion
    // button is left out (the circle is drawn as it is), and the strings come from the
    // embedded widget extension's "Widgets" table.

    @Test("Small Today widget with more tasks than fit", arguments: ScreenVariant.allCases)
    func todayWidgetSmall(_ variant: ScreenVariant) async throws {
        try await todayWidget(.small, variant)
    }

    @Test("Medium Today widget with more tasks than fit", arguments: ScreenVariant.allCases)
    func todayWidgetMedium(_ variant: ScreenVariant) async throws {
        try await todayWidget(.medium, variant)
    }

    @Test("Large Today widget with more tasks than fit", arguments: ScreenVariant.allCases)
    func todayWidgetLarge(_ variant: ScreenVariant) async throws {
        try await todayWidget(.large, variant)
    }

    // The tinted and clear Home Screens draw a widget in the accented rendering mode: the
    // system removes its background and draws its content in one colour, keeping only its
    // opacity (the circles, "Today" and Add as the accent group in the tint, the rest in
    // white). The view is drawn with `widgetRenderingMode` set to `.accented`, as WidgetKit
    // sets it, and the system's drawing is approximated (``TodayWidgetHomeScreen``): the
    // content as a mask filled with one colour, on a stand-in for the Home Screen's glass.
    // No circle keeps its priority colour, so the priority must be in words, "P1" and "P2"
    // beside the circles (December 2026 audit, H-9).

    @Test("Large Today widget on a tinted Home Screen")
    func todayWidgetTinted() async throws {
        try await todayWidget(.large, .dark, appearance: .tinted)
    }

    @Test("Large Today widget on a clear Home Screen")
    func todayWidgetClear() async throws {
        try await todayWidget(.large, .dark, appearance: .clear)
    }

    // Issue #128: what "Edit Widget" can change. The standard settings are the images above.

    @Test("Every Today widget size with small text and compact rows", arguments: ScreenVariant.allCases)
    func todayWidgetCompact(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let content = WidgetTodayContent(
            status: .ready, rows: fixture.todayWidgetRows() + fixture.todayWidgetRows(after: 12), openCount: 112,
            updatedAt: Fixtures.referenceDate)
        let style = TodayWidgetStyle(textSize: .small, rowSpacing: .compact)
        try await todayWidgets(
            TodayWidgetSize.allCases.map { TodayWidgetSample(size: $0, content: content, style: style) }, fixture,
            variant)
    }

    @Test("Today widgets set to the Inbox and to a project", arguments: ScreenVariant.allCases)
    func todayWidgetLists(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let account = SharedAccount(id: "account-1")
        let project = WidgetListID(account: account.id, place: .project("p1", namesake: nil))
        let inbox = WidgetListID(account: account.id, place: .inbox(nil))
        func content(_ source: WidgetTodayContent.Source, openCount: Int) -> WidgetTodayContent {
            WidgetTodayContent(
                status: .ready, account: account, rows: Array(fixture.todayWidgetRows().prefix(openCount)),
                openCount: openCount, updatedAt: Fixtures.referenceDate, source: source)
        }
        try await todayWidgets(
            [
                TodayWidgetSample(size: .small, content: content(.list(inbox, .inbox(workspace: nil)), openCount: 2)),
                TodayWidgetSample(
                    size: .medium, content: WidgetTodayContent(status: .gone, source: .list(project, .project(nil)))),
                TodayWidgetSample(size: .large, content: content(.list(project, .project("Renovation")), openCount: 12)),
            ], fixture, variant)
    }

    /// Several widgets, one below the other.
    private func todayWidgets(
        _ widgets: [TodayWidgetSample], _ fixture: ScreenFixture, _ variant: ScreenVariant,
        testName: String = #function
    ) async throws {
        let strings = try ScreenFixture.widgetStrings()
        let screen = VStack(alignment: .leading, spacing: 12) {
            ForEach(widgets) { widget in
                TodayWidgetContentView(
                    content: widget.content, date: Fixtures.referenceDate, size: widget.size, style: widget.style,
                    bundle: strings, calendar: fixture.calendar
                ) { _, circle in
                    circle
                }
                .padding(TodayWidgetSize.margin)
                .frame(width: widget.size.widgetFrame.width, height: widget.size.widgetFrame.height)
                .background { TodayWidgetHomeScreen.background(.fullColor) }
                .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { TodayWidgetHomeScreen.wallpaper(.fullColor) }
        try await snapshot(screen, fixture, variant, staticLayout: true, testName: testName)
    }

    /// How the Home Screen draws the widget (``todayWidgetTinted()``).
    enum TodayWidgetAppearance {
        case fullColor, tinted, clear
    }

    private func todayWidget(
        _ size: TodayWidgetSize, _ variant: ScreenVariant, appearance: TodayWidgetAppearance = .fullColor,
        testName: String = #function
    ) async throws {
        let fixture = ScreenFixture()
        let strings = try ScreenFixture.widgetStrings()
        // Twelve rows, the long title among the first, and 112 open tasks in all.
        let content = WidgetTodayContent(
            status: .ready, rows: fixture.todayWidgetRows(), openCount: 112, updatedAt: Fixtures.referenceDate)
        let frame = size.widgetFrame
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        let widget = TodayWidgetContentView(
            content: content, date: Fixtures.referenceDate, size: size, bundle: strings, calendar: fixture.calendar
        ) { _, circle in
            circle
        }
        .padding(TodayWidgetSize.margin)
        .environment(\.widgetRenderingMode, appearance == .fullColor ? .fullColor : .accented)
        .modifier(TodayWidgetHomeScreen(appearance: appearance))
        .frame(width: frame.width, height: frame.height)
        .background { TodayWidgetHomeScreen.background(appearance) }
        .clipShape(shape)
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background { TodayWidgetHomeScreen.wallpaper(appearance) }
        try await snapshot(widget, fixture, variant, staticLayout: true, testName: testName)
    }

    // MARK: Teams (issue #159)

    @Test("Projects with shared projects", arguments: ScreenVariant.allCases)
    func projectsShared(_ variant: ScreenVariant) async throws {
        // Assigned to me above the projects; the people symbol after Renovation and Family
        // calendar (owner decisions Q3 and Q5).
        let fixture = ScreenFixture(team: true)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                ProjectsScreen(lists: lists, scrollAnchor: .constant(nil), model: overview)
            }, fixture, variant,
            when: {
                overview.hasLoadedEverything && lists.team.team.sharesProjects && !lists.assigned.tasks.isEmpty
            }, redrawsUntilStable: variant == .ax5)
    }

    @Test("Shared project with assignees", arguments: ScreenVariant.allCases)
    func sharedProject(_ variant: ScreenVariant) async throws {
        // Renovation: the people symbol in the header, rows naming Alex and Sam; the user's
        // own and unassigned tasks name nobody. Every assigned row ends with the assignee's
        // initial, an unassigned one with nothing (issue #397).
        let fixture = ScreenFixture(team: true)
        try await snapshot(
            NavigationStack {
                ProjectScreen(
                    lists: fixture.lists, projectID: fixture.teamProject(.renovation), scrollAnchor: .constant(nil))
            }, fixture, variant, when: { fixture.teamProjectIsReady(.renovation) })
    }

    @Test("Project the user may only view", arguments: ScreenVariant.allCases)
    func viewerProject(_ variant: ScreenVariant) async throws {
        // Family calendar: "You can view this project", no add field, the circles off (Q6).
        let fixture = ScreenFixture(team: true)
        try await snapshot(
            NavigationStack {
                ProjectScreen(
                    lists: fixture.lists, projectID: fixture.teamProject(.familyCalendar), scrollAnchor: .constant(nil))
            }, fixture, variant, when: { fixture.teamProjectIsReady(.familyCalendar) })
    }

    @Test("Task detail with its assignee", arguments: ScreenVariant.allCases)
    func taskDetailAssignee(_ variant: ScreenVariant) async throws {
        // Renovation's quotes, assigned to Sam: the Assignee chip names Sam (issue #318's chips).
        let fixture = ScreenFixture(team: true, titles: [variant == .ax5 ? .quotes : .getQuotes])
        let task = fixture.teamTask("get-quotes")
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }, fixture, variant, when: { fixture.teamProjectIsReady(.renovation) })
    }

    @Test("Assigned to me", arguments: ScreenVariant.allCases)
    func assignedToMe(_ variant: ScreenVariant) async throws {
        // The paint order (today, P2), then the ladder without a date.
        let fixture = ScreenFixture(team: true)
        try await snapshot(
            NavigationStack {
                AssignedScreen(lists: fixture.lists, scrollAnchor: .constant(nil))
            }, fixture, variant,
            when: {
                let assigned = fixture.lists.assigned
                return assigned.tasks.count == 2 && assigned.tasks.allSatisfy { assigned.projectName(for: $0) != nil }
            }, redrawsUntilStable: variant == .ax5)
    }

    @Test("Member picker", arguments: ScreenVariant.allCases)
    func memberPicker(_ variant: ScreenVariant) async throws {
        // Renovation's tiles, unassigned: Unassigned checked, then the project's members
        // (the user as "You") with their roles.
        let fixture = ScreenFixture(team: true)
        let task = fixture.teamTask("pick-tiles")
        let detail = fixture.lists.detailModel(task.id, initialTask: task)
        try await snapshot(
            NavigationStack {
                TaskDetailAssigneeList(model: detail)
            }
            .task { await detail.run() }, fixture, variant)
    }

    // MARK: Profile pictures (issue #397)

    /// Gives the team sample invented pictures (`Fixtures.sampleAvatarJPEG`, drawn for the
    /// tests, nobody's photo): the user's own and Alex's. Sam has none and keeps the
    /// initial.
    private func addPictures(to fixture: ScreenFixture) async {
        var team = Fixtures.teamSample(fixture.language, now: Fixtures.referenceDate, calendar: fixture.calendar).team
        for membership in team.memberships.indices {
            for member in team.memberships[membership].members.indices
            where team.memberships[membership].members[member].id == Fixtures.teamMemberAlex {
                team.memberships[membership].members[member].avatarVersion = 1
            }
        }
        await fixture.fixtures.setTeam(team)
        await fixture.fixtures.setAvatar(Fixtures.sampleAvatarJPEG, version: 1, of: Fixtures.teamMemberAlex)
        await fixture.fixtures.setAvatar(Fixtures.sampleAvatarJPEG, version: 1, of: Fixtures.teamUser)
    }

    @Test("Member picker with profile pictures", arguments: ScreenVariant.allCases)
    func memberPickerWithPictures(_ variant: ScreenVariant) async throws {
        // Renovation's tiles: the user ("You") and Alex with their pictures, Sam with the
        // initial; every member with name and role beside it.
        let fixture = ScreenFixture(team: true)
        await addPictures(to: fixture)
        let lists = fixture.lists
        let task = fixture.teamTask("pick-tiles")
        let detail = lists.detailModel(task.id, initialTask: task)
        try await snapshot(
            NavigationStack {
                TaskDetailAssigneeList(model: detail)
            }
            .task { await detail.run() }, fixture, variant, expectedPictures: 2,
            when: { lists.team.ownAvatar != nil && lists.team.mayHaveAvatar(Fixtures.teamMemberAlex) })
    }

    @Test("Shared project with profile pictures in its rows", arguments: ScreenVariant.allCases)
    func sharedProjectWithPictures(_ variant: ScreenVariant) async throws {
        // Renovation: the user's and Alex's rows end with their pictures, Sam's with the
        // initial, the unassigned one with nothing.
        let fixture = ScreenFixture(team: true)
        await addPictures(to: fixture)
        let lists = fixture.lists
        try await snapshot(
            NavigationStack {
                ProjectScreen(lists: lists, projectID: fixture.teamProject(.renovation), scrollAnchor: .constant(nil))
            }, fixture, variant,
            // At AX5 the fifth task (Return the borrowed ladder) is below the viewport.
            expectedPictures: variant == .ax5 ? 2 : 3,
            when: {
                fixture.teamProjectIsReady(.renovation) && lists.team.ownAvatar != nil
                    && lists.team.mayHaveAvatar(Fixtures.teamMemberAlex)
            })
    }

    @Test("Projects with the account's profile picture", arguments: ScreenVariant.allCases)
    func projectsWithOwnPicture(_ variant: ScreenVariant) async throws {
        // The account button and Assigned to me show the user's picture.
        let fixture = ScreenFixture(team: true)
        await addPictures(to: fixture)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            TabRoot(fixture) {
                ProjectsScreen(lists: lists, scrollAnchor: .constant(nil), model: overview)
            }, fixture, variant, expectedPictures: 1,
            when: {
                overview.hasLoadedEverything && lists.team.team.sharesProjects && !lists.assigned.tasks.isEmpty
                    && lists.team.ownAvatar != nil
            })
    }

    @Test("Settings with the account's profile picture", arguments: ScreenVariant.allCases)
    func settingsWithOwnPicture(_ variant: ScreenVariant) async throws {
        // The account card: the picture, the name beside it.
        let fixture = ScreenFixture(team: true)
        await addPictures(to: fixture)
        let lists = fixture.lists
        let account = SignedInAccount(
            server: try ServerAddress(parsing: "opentodo.example.com"), connectionMode: .tunnelOnly,
            accountName: "Robin")
        try await snapshot(
            SheetHost {
                SettingsSheet(account: account, status: lists.status, onSignOut: {})
            }, fixture, variant, expectedPictures: 1, when: { lists.team.ownAvatar != nil })
    }

    @Test("Settings with the account's initial", arguments: ScreenVariant.allCases)
    func settingsWithInitial(_ variant: ScreenVariant) async throws {
        // No picture on the server: the initial of the account's name on the accent.
        let fixture = ScreenFixture(team: true)
        let account = SignedInAccount(
            server: try ServerAddress(parsing: "opentodo.example.com"), connectionMode: .tunnelOnly,
            accountName: "Robin")
        try await snapshot(
            SheetHost {
                SettingsSheet(account: account, status: fixture.lists.status, onSignOut: {})
            }, fixture, variant)
    }

    // MARK: iPhone Duo, light and dark (issue #291)

    @Test("Today on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func todayOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            TabRoot(fixture) { TodayScreen(lists: fixture.lists, scrollAnchor: .constant(nil)) }, fixture, variant,
            on: display)
    }

    @Test("Inbox on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func inboxOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            TabRoot(fixture) { InboxScreen(lists: fixture.lists, scrollAnchor: .constant(nil)) }, fixture, variant,
            on: display)
    }

    @Test("Upcoming on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func upcomingOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            TabRoot(fixture) { UpcomingScreen(lists: fixture.lists, scrollAnchor: .constant(nil)) }, fixture,
            variant, on: display)
    }

    @Test("Projects on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func projectsOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            TabRoot(fixture) {
                ProjectsScreen(lists: fixture.lists, scrollAnchor: .constant(nil), model: overview)
            }, fixture, variant, on: display, when: { overview.hasLoadedEverything })
    }

    @Test("A project on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func projectOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // Work: two sections (Meetings, Planning), tasks with priorities and due dates.
        let fixture = ScreenFixture()
        let work = Fixtures.SampleProject.work.id(fixture.language)
        try await snapshot(
            NavigationStack {
                ProjectScreen(lists: fixture.lists, projectID: work, scrollAnchor: .constant(nil))
            }
            .environment(\.quickAdd, fixture.quickAdd()), fixture, variant, on: display)
    }

    @Test("Search on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func searchOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // Two tasks match: the call with the Tokyo office and the review with the New York one.
        let fixture = ScreenFixture()
        let query = fixture.language == .german ? "Büro" : "office"
        // Searched at once when the lists start (`SearchModel.run()`).
        fixture.lists.search.query = query
        // The results are there before the first layout.
        let search = fixture.lists.search
        // With text in the field, iOS collapses the large title at a moment of its own
        // choosing: the same case was drawn large in one run and inline in the next. The
        // inline title is the one a person sees while searching, so it is drawn inline.
        try await snapshot(
            TabRoot(fixture) {
                SearchScreen(lists: fixture.lists, query: .constant(query))
                    .navigationBarTitleDisplayMode(.inline)
            }, fixture, variant,
            on: display, when: { search.phase == .results })
    }

    @Test("Search shows a skipped occurrence", arguments: ScreenVariant.appearances)
    func searchSkippedOccurrence(_ variant: ScreenVariant) async throws {
        // The sample's skipped occurrence of watering the vegetable beds (issue #417): its
        // row says Skipped, with the skip symbol in place of the filled checkmark.
        let fixture = ScreenFixture()
        let query = fixture.language == .german ? "Gemüsebeet" : "vegetable"
        fixture.lists.search.query = query
        let search = fixture.lists.search
        // Drawn inline, as "Search on iPhone Duo" is.
        try await snapshot(
            TabRoot(fixture) {
                SearchScreen(lists: fixture.lists, query: .constant(query))
                    .navigationBarTitleDisplayMode(.inline)
            }, fixture, variant, when: { search.phase == .results })
    }

    @Test("Task detail on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func taskDetailOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // Due in two days, its deadline passed yesterday, in a project.
        let fixture = ScreenFixture(titles: [.cancelGym])
        let task = fixture.task(.cancelMembership)
        try await snapshot(
            NavigationStack {
                TaskDetailScreen(lists: fixture.lists, taskID: task.id, initialTask: task)
            }, fixture, variant, on: display)
    }

    @Test("Quick Add with a typed title on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func quickAddOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // A title in the editor (black in light mode, white in dark mode) and a priority.
        let fixture = ScreenFixture()
        let model = fixture.quickAdd()
        model.present(in: .today)
        model.title = fixture.task(.expenseReport).title
        model.priority = 1
        try await snapshot(
            SheetHost { QuickAddView(model: model, style: .sheet) }, fixture, variant, on: display)
    }

    @Test("Settings on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func settingsOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            SheetHost {
                SettingsSheet(account: .placeholder, status: fixture.lists.status, onSignOut: {})
            }, fixture, variant, on: display)
    }

    @Test("Settings › Appearance on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func appearanceSettingsOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // The page as the sheet pushes it: the accents, each in its light or dark form.
        let fixture = ScreenFixture()
        let context = SettingsContext(
            account: .placeholder, accountStatus: nil, status: fixture.lists.status,
            model: SettingsModel(repository: fixture.repository, platform: .iPhone))
        try await snapshot(
            SheetHost {
                NavigationStack {
                    Form {
                        SettingsPageContent(page: .appearance, context: context)
                    }
                    .navigationTitle(SettingsPage.appearance.title)
                    .navigationBarTitleDisplayMode(.inline)
                }
            }, fixture, variant, on: display)
    }

    @Test("Sign-in on iPhone Duo", arguments: ScreenDisplay.duo, ScreenVariant.appearances)
    func signInOnDuo(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // The server step after a failed probe (offline): the address, the error banner
        // with its actions, and Cancel, as when sign-in was started from the onboarding.
        let fixture = ScreenFixture()
        let model = SignInModel(service: FakeSignInService(scenario: .offline), defaultServer: "opentodo.example.com")
        await model.submitServer()
        try await snapshot(
            SignInFlowView(model: model, onCancel: {})
                .environment(\.signInFocusesFields, false), fixture, variant, on: display)
    }

    // MARK: Regular width: the system sidebar (issues #314 and #382)

    // The shell's regular-width layout (`WideSidebarLayout`) at the open iPhone Duo's size
    // and at an iPad's, landscape and portrait. What to look for (issue #382): nothing of
    // the list is under the sidebar: rows, headings, the large title and its date, the
    // account button, the Add Task bar.

    @Test(
        "Regular width: Today with its overdue tasks, the sidebar shown",
        arguments: ScreenDisplay.regularWidth, ScreenVariant.allCases)
    func regularWidthToday(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // The sidebar with the lists, projects, labels, Completed and Trash; Today with
        // Overdue in the list column, Add task at the bottom.
        let fixture = ScreenFixture { data in
            let garden = Fixtures.SampleProject.garden.id(FixtureScenario.uiLanguage)
            guard let index = data.projects.firstIndex(where: { $0.id == garden }) else { return }
            data.projects[index].isArchived = true
        }
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            wideSidebar(fixture, NavigationState(selection: .today), overview), fixture, variant, on: display,
            when: { !lists.today.tasks.isEmpty && overview.hasLoadedEverything },
            redrawsUntilStable: true)
    }

    @Test(
        "Regular width: a project chosen in the sidebar",
        arguments: ScreenDisplay.regularWidth, ScreenVariant.appearances)
    func regularWidthProject(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // Work chosen in the sidebar: its row selected, the project in the list column.
        let fixture = ScreenFixture()
        let work = Fixtures.SampleProject.work.id(fixture.language)
        let state = NavigationState(selection: .inbox).selectingWideSidebarItem(.project(work))
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            wideSidebar(fixture, state, overview), fixture, variant, on: display,
            when: { lists.projects.name(for: work) != nil && overview.hasLoadedEverything },
            redrawsUntilStable: true)
    }

    @Test(
        "Regular width: Today with the sidebar hidden",
        arguments: ScreenDisplay.regularWidth, ScreenVariant.appearances)
    func regularWidthSidebarHidden(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        // The sidebar hidden: the list across the window, the system's button brings it back.
        let fixture = ScreenFixture()
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            wideSidebar(fixture, NavigationState(selection: .today), overview, prefersSidebar: false), fixture,
            variant, on: display,
            when: { !lists.today.tasks.isEmpty && overview.hasLoadedEverything },
            // The Add Task bar's glass can still change after the settle time.
            redrawsUntilStable: true)
    }

    @Test("Regular width with shared projects, Assigned to me chosen", arguments: ScreenVariant.allCases)
    func regularWidthTeam(_ variant: ScreenVariant) async throws {
        // Issue #334: Assigned to me under Upcoming, chosen, with its count.
        let fixture = ScreenFixture(team: true)
        let state = NavigationState(selection: .today).selectingWideSidebarItem(.assigned)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            wideSidebar(fixture, state, overview), fixture, variant, on: .duoOpen,
            when: {
                !lists.assigned.tasks.isEmpty && lists.team.team.sharesProjects && overview.hasLoadedEverything
            },
            // Let the list separators settle after the assigned rows arrive.
            redrawsUntilStable: true)
    }

    /// The projects' rings, colours and open counts belong to the rows, not to the icon style:
    /// a project, its sub-project and an archived one (chosen, so its group is open), in the
    /// three styles, on an iPad and in the narrow sidebar of the open Duo. At AX5 they are below
    /// the window's end; `testProjectProgressAtTheLargestTextSize` scrolls to them.
    @Test("Regular width: project progress in every sidebar style", arguments: ProgressLook.allCases)
    func regularWidthProjectProgress(_ look: ProgressLook) async throws {
        let fixture = ScreenFixture { data in
            let work = Fixtures.SampleProject.work.id(FixtureScenario.uiLanguage)
            guard let index = data.projects.firstIndex(where: { $0.id == work }) else { return }
            data.projects[index].isArchived = true
        }
        let work = Fixtures.SampleProject.work.id(fixture.language)
        let state = NavigationState(selection: .inbox).selectingWideSidebarItem(.project(work))
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        let settings = try #require(UserDefaults(suiteName: "snapshots.sidebar-style"))
        settings.set(look.style.rawValue, forKey: SidebarStyle.key)
        defer { settings.removePersistentDomain(forName: "snapshots.sidebar-style") }
        try await snapshot(
            wideSidebar(fixture, state, overview).defaultAppStorage(settings), fixture, look.variant,
            on: look.display, prefix: look.style.rawValue,
            when: { overview.hasLoadedEverything && !overview.archivedItems.isEmpty },
            redrawsUntilStable: true)
    }

    // MARK: Several servers

    // Alpha and Beta of `SwitchingFixture`, Alpha open, over the workspace sample's lists with
    // Team chosen. What to look for: "Alpha · Team" once per window, in the sidebar's header or
    // below the list's title, never in both; the favorites of both servers; no other row about
    // servers; the projects with their rings and counts as with one server.

    @Test(
        "Regular width with several servers",
        arguments: [ScreenDisplay.duoOpen, .padLandscape], ScreenVariant.allCases)
    func regularWidthServers(_ display: ScreenDisplay, _ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture(workspaces: true)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            wideSidebar(fixture, NavigationState(selection: .today), overview).severalServers(), fixture, variant,
            on: display,
            when: { !lists.today.tasks.isEmpty && overview.hasLoadedEverything && lists.workspaces.isVisible },
            redrawsUntilStable: true)
    }

    @Test("Today with several servers", arguments: ScreenVariant.allCases)
    func todayWithServers(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture(workspaces: true)
        let lists = fixture.lists
        try await snapshot(
            phoneTabs(fixture, NavigationState(selection: .today)).severalServers(), fixture, variant,
            when: { !lists.today.tasks.isEmpty && lists.workspaces.isVisible })
    }

    @Test("Projects with several servers", arguments: ScreenVariant.allCases)
    func projectsWithServers(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture(workspaces: true)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            NavigationStack {
                ProjectsScreen(lists: lists, scrollAnchor: .constant(nil), model: overview)
                    .modifier(NamedPlace(lists: lists))
            }
            .severalServers(), fixture, variant,
            when: { overview.hasLoadedEverything && lists.workspaces.isVisible })
    }

    /// What a window shows for a moment after the server changed in another one: whole, clear
    /// of the window's edges, and readable over the list.
    @Test("The notice about a server opened in another window", arguments: ScreenVariant.allCases)
    func switchNotice(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture(workspaces: true)
        let lists = fixture.lists
        let (overview, observing) = observedOverview(fixture)
        defer { observing.cancel() }
        try await snapshot(
            wideSidebar(fixture, NavigationState(selection: .today), overview).severalServers()
                .overlay(alignment: .top) { SwitchNoticeView(name: "Alpha · Team") {} },
            fixture, variant, on: .padPortrait,
            when: { !lists.today.tasks.isEmpty && overview.hasLoadedEverything && lists.workspaces.isVisible },
            redrawsUntilStable: true)
    }

    /// The shell's regular-width layout on the fixtures, at `state`, its sidebar on
    /// `overview`.
    private func wideSidebar(
        _ fixture: ScreenFixture, _ state: NavigationState, _ overview: ProjectsOverviewModel,
        prefersSidebar: Bool = true
    ) -> some View {
        let lists = fixture.lists
        let context = QuickAddContext(destination: state.selection, path: state.path(for: state.selection))
        return WideSidebarLayout(
            lists: lists, navigation: .constant(state), account: .placeholder,
            accessory: PhoneAccessory(context: context, undo: lists.undo), overview: overview,
            prefersSidebar: .constant(prefersSidebar), onOpenTask: { _ in }
        ) {}
        .environment(\.quickAdd, fixture.quickAdd())
    }

    /// The model of the Projects list and of the sidebar, observing from now on. A screen
    /// that makes its own starts observing when it appears, and its projects, rings, labels
    /// and label counts then arrive after the first layout, one by one and in an order that
    /// differs between runs; the list was drawn a point apart from one run to the next.
    /// With this model and `when: { overview.hasLoadedEverything }` the first layout has
    /// them all. Cancel `observing` when the test ends.
    private func observedOverview(
        _ fixture: ScreenFixture
    ) -> (model: ProjectsOverviewModel, observing: Task<Void, Never>) {
        let model = fixture.lists.projectsOverviewModel()
        return (model, Task { await model.run() })
    }

    /// The Inbox in the shell's tabs after its first task was completed: the accessory says
    /// "Completed: …" with Undo and Add task, and keeps saying it.
    private func inboxAfterCompleting(_ fixture: ScreenFixture) async throws -> some View {
        let lists = fixture.lists
        lists.undo.autoDismissesToast = false
        let task = try #require(fixture.dataset.tasks.first { $0.isInInbox && $0.parentID == nil && !$0.isCompleted })
        #expect(await lists.undo.toggleCompletion(of: task, playsFeedback: false))
        return phoneTabs(fixture, NavigationState(selection: .inbox))
    }

    /// The shell's tabs on the fixtures, at `state`.
    private func phoneTabs(_ fixture: ScreenFixture, _ state: NavigationState) -> some View {
        let lists = fixture.lists
        let context = QuickAddContext(destination: state.selection, path: state.path(for: state.selection))
        return PhoneTabs(
            lists: lists, navigation: .constant(state), account: .placeholder,
            accessory: PhoneAccessory(context: context, undo: lists.undo), onOpenTask: { _ in }
        ) {}
        .environment(\.quickAdd, fixture.quickAdd())
    }

    @Test("Completed day headings", arguments: ScreenVariant.allCases)
    func completed(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let state = NavigationState(selection: .projects, paths: [.projects: [.completed]])
        try await snapshot(phoneTabs(fixture, state), fixture, variant)
    }

    @Test("Today with Increase Contrast and Differentiate Without Color", arguments: ScreenVariant.appearances)
    func todayWithoutColor(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let contrast: ScreenVariant = variant == .dark ? .darkContrast : .lightContrast
        try await snapshot(
            phoneTabs(fixture, NavigationState(selection: .today))
                .environment(\._accessibilityDifferentiateWithoutColor, true),
            fixture, contrast, when: { fixture.lists.today.hasLoaded })
    }

    @Test("Empty Today with the capture accessory", arguments: ScreenVariant.allCases)
    func emptyToday(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture { $0.tasks.removeAll() }
        try await snapshot(
            phoneTabs(fixture, NavigationState(selection: .today)), fixture, variant,
            when: { fixture.lists.today.hasLoaded })
    }

    @Test("Empty Inbox with the capture accessory", arguments: ScreenVariant.allCases)
    func emptyInbox(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture { $0.tasks.removeAll() }
        try await snapshot(
            phoneTabs(fixture, NavigationState(selection: .inbox)), fixture, variant,
            when: { fixture.lists.inbox.hasLoaded })
    }

    /// TestFlight feedback: Undo and the compact Add task button read as one control.
    @Test("Undo set apart from Add task in the capture accessory", arguments: ScreenVariant.allCases)
    func undoInAccessory(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            try await inboxAfterCompleting(fixture), fixture, variant,
            when: { fixture.lists.inbox.hasLoaded && fixture.lists.undo.toast != nil })
    }

    /// Button Shapes (Settings › Accessibility; "Show Borders" from iOS 26.1) draws a shape
    /// behind Undo and Add task, plain buttons the system leaves alone (audit H-17).
    @Test("Undo and Add task with Button Shapes", arguments: [ScreenVariant.light])
    func undoInAccessoryWithButtonShapes(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        try await snapshot(
            try await inboxAfterCompleting(fixture).environment(\._accessibilityShowButtonShapes, true), fixture,
            variant, when: { fixture.lists.inbox.hasLoaded && fixture.lists.undo.toast != nil })
    }

    @Test("Project editor with Save enabled on open Duo", arguments: ScreenVariant.appearances)
    func projectEditorOnDuo(_ variant: ScreenVariant) async throws {
        let fixture = ScreenFixture()
        let project = try #require(fixture.dataset.projects.first)
        try await snapshot(
            SheetHost {
                StructureEditorSheet(route: .editProject(project), structure: fixture.lists.structure)
            }, fixture, variant, on: .duoOpen)
    }

    // MARK: Helpers

    /// The Today & Upcoming page as the Settings sheet pushes it, with `events`.
    private func planningPage(_ fixture: ScreenFixture, events: CalendarEventsModel) -> some View {
        let context = SettingsContext(
            account: .placeholder, accountStatus: nil, status: fixture.lists.status,
            model: SettingsModel(repository: fixture.repository, platform: .iPhone))
        return SheetHost {
            NavigationStack {
                Form {
                    SettingsPageContent(page: .planning, context: context)
                }
                .navigationTitle(SettingsPage.planning.title)
                .navigationBarTitleDisplayMode(.inline)
            }
            .environment(\.calendarEvents, events)
        }
    }

    /// Settings › Today & Upcoming's Calendar Events section by itself, as the page shows
    /// it below Weekend and Tasks.
    private func calendarEventsSection(_ events: CalendarEventsModel) -> some View {
        SheetHost {
            NavigationStack {
                Form {
                    CalendarEventsSettingsSection(model: events)
                }
                .navigationTitle(SettingsPage.planning.title)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    /// Calendar Events turned on, on the invented calendars and events around the reference
    /// date (`Fixtures.calendarEvents`), with the sample settings' calendar turned off. Never
    /// the device's calendars.
    private func calendarEvents(
        _ fixture: ScreenFixture, access: CalendarAccess = .fullAccess
    ) async -> CalendarEventsModel {
        let source = FixtureCalendarEventSource(
            access: access, answer: access, calendars: Fixtures.deviceCalendars(fixture.language),
            events: Fixtures.calendarEvents(fixture.language, now: Fixtures.referenceDate, calendar: fixture.calendar))
        let preferences = CalendarEventsPreferences(
            isEnabled: true, hiddenCalendarIDs: Fixtures.calendarEventsHiddenCalendars)
        let model = CalendarEventsModel(
            store: InMemoryCalendarEventsPreferencesStore(preferences), source: source,
            now: { Fixtures.referenceDate })
        await model.refresh()
        // The days Today and Upcoming show, read before the image is taken: the lists ask
        // for them in a `.task`, which may not have run by then.
        let lastDay = fixture.calendar.date(byAdding: .day, value: 14, to: Fixtures.referenceDate)
            .map { CalendarDay($0, in: fixture.calendar) }
        if let lastDay {
            await model.show(through: lastDay, dayStartMinutes: 0, calendar: fixture.calendar)
        }
        return model
    }

    /// The share of pixels that must match, and how close each must be: Liquid Glass and
    /// the sheet's shadow are drawn with slight differences between runs. Moved, clipped or
    /// changed text still fails.
    private static let precision: Float = 0.999
    private static let perceptualPrecision: Float = 0.98

    /// Draws `content` on the fixture data and compares it with its reference, which is
    /// recorded when missing (and the test fails once). A case with a filed layout bug
    /// (``KnownLayoutIssue``) has no reference: its image is recorded on every run, into
    /// Tests/__Snapshots__/KnownIssues/ (ignored by git, CI's `snapshot-known-issues` artifact),
    /// and reported as a known issue.
    private func snapshot(
        _ content: some View,
        _ fixture: ScreenFixture,
        _ variant: ScreenVariant,
        on display: ScreenDisplay = .iPhone,
        prefix: String? = nil,
        expectedPictures: Int = 0,
        staticLayout: Bool = false,
        when ready: @MainActor () -> Bool = { true },
        presentedContentReady: @MainActor () -> Bool = { true },
        redrawsUntilStable: Bool = false,
        fileID: StaticString = #fileID,
        filePath: StaticString = #filePath,
        testName: String = #function,
        line: UInt = #line,
        column: UInt = #column
    ) async throws {
        let started = ContinuousClock.now
        defer {
            let duration = started.duration(to: .now)
            let identity = "\(testName) \(variant.rawValue) \(fixture.language.rawValue) \(display)"
            print("Snapshot \(identity) took \(duration)")
        }
        let lists = fixture.lists
        let observing = Task { await lists.run() }
        defer { observing.cancel() }
        // Data that changes what the screen lays out is there before its first layout,
        // so that layout is the one drawn: rows arriving later can collapse a large title
        // in one run and not in the next.
        // A busy simulator can take longer to deliver the initial repository
        // observations than the UI needs to settle. Never compare a loading list.
        let deadline = ContinuousClock.now + .seconds(30)
        while !ready(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(
            ready(),
            "Fixture timeout (30s): \(testName) \(display) \(variant) \(fixture.language.rawValue)")
        let image = try await ScreenWindow.draw(
            content.screenContext(fixture, variant), staticLayout: staticLayout, variant: variant, display: display,
            expectedPictures: expectedPictures, presentedContentReady: presentedContentReady,
            redrawsUntilStable: redrawsUntilStable)
        let known = KnownLayoutIssue.all.first {
            $0.test == testName && $0.display == display && $0.variant == variant
                && $0.languages.contains(fixture.language)
        }
        let name = [prefix, display.namePrefix, variant.rawValue, fixture.language.rawValue].compactMap { $0 }
            .joined(separator: "-")
        verify(
            image, named: name, known: known, fileID: fileID,
            filePath: filePath, testName: testName, line: line, column: column)
    }

    /// On iOS 27.0 at AX5, UIKit renders the two Projects bar symbols at either
    /// of two scales, even after repeated layout. Accept only the two observed bars.
    /// The title and list below the bar always use the case's own reference.
    private static func screenStrategy(
        named name: String, testName: String, directory: URL
    ) -> Snapshotting<UIImage, UIImage> {
        var strategy = Snapshotting<UIImage, UIImage>.image(
            precision: precision, perceptualPrecision: perceptualPrecision, scale: 2)
        let barURL = directory.appendingPathComponent("projects-toolbar-alt.\(name).png")
        guard ["ax5-de", "ax5-en"].contains(name),
            ["projects(_:)", "projectsInWorkspace(_:)", "projectsShared(_:)"].contains(testName),
            let bar = UIImage(contentsOfFile: barURL.path),
            let toolbar = bar.cgImage, toolbar.width == 804, toolbar.height == 224
        else { return strategy }

        let compare = strategy.diffing.diffV2
        strategy.diffing.diffV2 = { reference, actual in
            guard let failure = compare(reference, actual) else { return nil }
            guard let old = reference.cgImage, let new = actual.cgImage,
                old.width == toolbar.width, old.height > toolbar.height,
                new.width == old.width, new.height == old.height
            else { return failure }

            let top = CGRect(x: 0, y: 0, width: toolbar.width, height: toolbar.height)
            let body = CGRect(x: 0, y: toolbar.height, width: old.width, height: old.height - toolbar.height)
            guard let actualBar = new.cropping(to: top),
                let oldBody = old.cropping(to: body), let newBody = new.cropping(to: body),
                compare(UIImage(cgImage: toolbar), UIImage(cgImage: actualBar)) == nil,
                compare(UIImage(cgImage: oldBody), UIImage(cgImage: newBody)) == nil
            else { return failure }
            return nil
        }
        return strategy
    }

    /// Compares `image` with its reference, or records it as the image of a known issue.
    /// Synchronous, so `withKnownIssue` and `withSnapshotTesting` are their synchronous
    /// forms.
    private func verify(
        _ image: UIImage,
        named name: String,
        known: KnownLayoutIssue?,
        fileID: StaticString,
        filePath: StaticString,
        testName: String,
        line: UInt,
        column: UInt
    ) {
        let snapshots = URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("__Snapshots__", isDirectory: true)
        let directory = snapshots.appendingPathComponent("ScreenSnapshotTests", isDirectory: true)
        let strategy = Self.screenStrategy(named: name, testName: testName, directory: directory)
        let compare = { (folder: String) in
            let failure = verifySnapshot(
                of: image,
                as: strategy,
                named: name,
                snapshotDirectory: snapshots.appendingPathComponent(folder, isDirectory: true).path,
                fileID: fileID,
                file: filePath,
                testName: testName,
                line: line,
                column: column
            )
            if let failure {
                Issue.record(
                    Comment(rawValue: failure),
                    sourceLocation: SourceLocation(
                        fileID: "\(fileID)", filePath: "\(filePath)", line: Int(line), column: Int(column)))
            }
        }
        guard let known else {
            compare("ScreenSnapshotTests")
            return
        }
        withKnownIssue("#\(known.issue): \(known.summary)") {
            withSnapshotTesting(record: .all) { compare("KnownIssues/ScreenSnapshotTests") }
        }
    }
}

/// A case whose image shows a layout bug that is filed but not fixed: its image is not a
/// reference (docs/workflow.md, "Snapshot tests"). Remove the entry with the fix, then
/// record and review the references.
struct KnownLayoutIssue {
    /// The test function, as `#function` names it.
    let test: String
    var display: ScreenDisplay = .iPhone
    let variant: ScreenVariant
    let languages: Set<FixtureLanguage>
    let issue: Int
    let summary: String

    static let all: [KnownLayoutIssue] = []
}

/// Light and dark at the default text size, and light at the largest accessibility size.
enum ScreenVariant: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case light
    case dark
    case ax5
    case lightContrast = "light-contrast"
    case darkContrast = "dark-contrast"

    static let allCases: [ScreenVariant] = [.light, .dark, .ax5]
    static let withContrast = allCases + [.lightContrast, .darkContrast]

    var testDescription: String { rawValue }

    /// Light and dark at the default text size, for the iPhone Duo screens.
    static let appearances: [ScreenVariant] = [.light, .dark]

    var colorScheme: ColorScheme { self == .dark || self == .darkContrast ? .dark : .light }

    var hasIncreasedContrast: Bool { self == .lightContrast || self == .darkContrast }

    var dynamicTypeSize: DynamicTypeSize {
        self == .ax5 ? PreviewVariant.largestTextSize : PreviewVariant.defaultTextSize
    }

    var contentSizeCategory: UIContentSizeCategory {
        self == .ax5 ? .accessibilityExtraExtraExtraLarge : .large
    }
}

/// The display a screen is drawn on: the pinned iPhone 17's, one of iPhone Duo's two
/// (issue #187), or an iPad's (11-inch, for the regular-width layout). Duo's size classes
/// are an assumption until checked on a device, as in the design system's `DuoDisplay`:
/// compact width folded, like an iPhone in portrait; regular width and height open.
enum ScreenDisplay: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case iPhone
    /// The cover display: 466 × 678 pt.
    case duoFolded
    /// The inner display: 951 × 669 pt, wider than tall.
    case duoOpen
    /// An 11-inch iPad in landscape: 1180 × 820 pt.
    case padLandscape
    /// An 11-inch iPad in portrait: 820 × 1180 pt.
    case padPortrait

    /// iPhone Duo's displays.
    static let duo: [ScreenDisplay] = [.duoFolded, .duoOpen]

    /// The displays of the regular-width layout (`WideSidebarLayout`).
    static let regularWidth: [ScreenDisplay] = [.duoOpen, .padLandscape, .padPortrait]

    var testDescription: String { rawValue }

    /// The display, in points.
    var size: CGSize {
        switch self {
        case .iPhone: CGSize(width: 402, height: 874)
        case .duoFolded: CGSize(width: 466, height: 678)
        case .duoOpen: CGSize(width: 951, height: 669)
        case .padLandscape: CGSize(width: 1180, height: 820)
        case .padPortrait: CGSize(width: 820, height: 1180)
        }
    }

    /// The size classes the window sets; `nil` for the simulator's own (iPhone 17).
    var sizeClasses: (horizontal: UIUserInterfaceSizeClass, vertical: UIUserInterfaceSizeClass)? {
        switch self {
        case .iPhone: nil
        case .duoFolded: (.compact, .regular)
        case .duoOpen, .padLandscape, .padPortrait: (.regular, .regular)
        }
    }

    /// The start of the image's name; `nil` for the iPhone, whose names predate iPhone
    /// Duo (`quickAddSheet-_.dark-en.png`).
    var namePrefix: String? {
        switch self {
        case .iPhone: nil
        case .duoFolded: "duo-folded"
        case .duoOpen: "duo-open"
        case .padLandscape: "pad-landscape"
        case .padPortrait: "pad-portrait"
        }
    }
}

/// The sample data at the fixtures' reference date, in the test run's language.
@MainActor
struct ScreenFixture {
    let language: FixtureLanguage
    let calendar: Calendar
    let dataset: FixtureDataset
    /// The sample data itself, for scripting what only the fixture store can (place search).
    let fixtures: FixtureRepository
    /// What the screens read: ``fixtures``, or ``fixtures`` through the workspace switcher.
    let repository: any Repository
    let lists: TaskLists

    /// - Parameters:
    ///   - workspaces: `true` for `Fixtures.workspaceSample` seen through the workspace
    ///     switcher with its second workspace, Team, chosen (issue #196), as the app's
    ///     windows see an account with two workspaces.
    ///   - team: `true` for `Fixtures.teamSample`, with its two shared projects and the
    ///     user Robin (issue #159).
    ///   - titles: one-line titles that replace the sample's, for the task detail's
    ///     snapshots (``DetailTitle``, issue #340).
    ///   - adjust: changes to the sample data before the store is made (a task whose note
    ///     is a document, issue #321).
    init(
        workspaces: Bool = false, team: Bool = false, titles: [DetailTitle] = [],
        adjust: (inout FixtureDataset) -> Void = { _ in }
    ) {
        language = FixtureScenario.uiLanguage
        var calendar = Fixtures.referenceCalendar
        calendar.locale = Locale.current
        self.calendar = calendar
        let now = Fixtures.referenceDate
        var workspaceList: [Workspace] = []
        var data: FixtureDataset
        var teamData = Team.none
        if team {
            let sample = Fixtures.teamSample(language, now: now, calendar: calendar)
            data = sample.data
            teamData = sample.team
        } else if workspaces {
            let sample = Fixtures.workspaceSample(language, now: now, calendar: calendar)
            data = sample.data
            workspaceList = sample.workspaces
        } else {
            data = Fixtures.sample(language, now: now, calendar: calendar)
        }
        for title in titles {
            let id = TaskID("fixture-\(language.rawValue)-\(title.key)")
            guard let index = data.tasks.firstIndex(where: { $0.id == id }) else {
                preconditionFailure("The sample data has no task \(title.key)")
            }
            data.tasks[index].title = title.text(in: language)
        }
        adjust(&data)
        dataset = data
        fixtures = FixtureRepository(
            projects: dataset.projects, tasks: dataset.tasks, sections: dataset.sections, labels: dataset.labels,
            places: dataset.places, reminders: dataset.reminders,
            comments: Fixtures.sampleComments(language, now: now, calendar: calendar), calendar: calendar, now: { now },
            workspaces: workspaceList, team: teamData)
        if let team = workspaceList.last, workspaces {
            let choices = InMemoryWorkspaceChoiceStore(["snapshots": team.id])
            repository = WorkspaceScopedRepository(
                base: fixtures, selection: WorkspaceSelection(account: "snapshots", store: choices))
        } else {
            repository = fixtures
        }
        lists = TaskLists(repository: repository, now: { now }, calendar: calendar)
    }

    /// Quick Add on the fixtures, with no stored draft.
    func quickAdd() -> QuickAddModel {
        QuickAddModel(
            repository: repository, projects: lists.projects, store: InMemoryQuickAddDraftStore(),
            calendar: calendar, now: { Fixtures.referenceDate })
    }

    func task(_ key: Fixtures.SampleTask) -> TaskItem {
        guard let task = dataset.tasks.first(where: { $0.id == key.id(language) }) else {
            preconditionFailure("The sample data has no task \(key.rawValue)")
        }
        return task
    }

    /// The shared projects of `Fixtures.teamSample`.
    enum TeamProject: String {
        case renovation
        case familyCalendar = "family-calendar"
    }

    func teamProject(_ project: TeamProject) -> ProjectID {
        ProjectID("fixture-\(language.rawValue)-\(project.rawValue)")
    }

    // Project rows can arrive before the name and membership used by the header and assignees.
    func teamProjectIsReady(_ project: TeamProject) -> Bool {
        let id = teamProject(project)
        return lists.projects.name(for: id) != nil && lists.team.isShared(id)
    }

    /// A task of `Fixtures.teamSample` by its key, such as `get-quotes`.
    func teamTask(_ key: String) -> TaskItem {
        let id = TaskID("fixture-\(language.rawValue)-\(key)")
        guard let task = dataset.tasks.first(where: { $0.id == id }) else {
            preconditionFailure("The team sample has no task \(key)")
        }
        return task
    }

    /// The detail of "Buy milk" after the server refused a change to it (issue #299): a
    /// new title, a deadline and a priority. The task shows the server's values and says
    /// "Change refused"; the user's values are kept for "Keep Server's Version".
    func refusedDetail() async throws -> TaskDetailModel {
        let original = task(.buyMilk)
        var edited = original
        // A short title, so the sheet shows every row and its action.
        edited.title = task(.expenseReport).title
        edited.deadline = CalendarDay(Fixtures.referenceDate, in: calendar).adding(days: 3)
        edited.priority = 1
        await fixtures.setFailure(.rejecting(reason: "forbidden"))
        _ = try await repository.perform(try #require(Command.update(original, to: edited)))
        await fixtures.setFailure(nil)
        let detail = lists.detailModel(original.id, initialTask: original)
        let observing = Task { await detail.run() }
        defer { observing.cancel() }
        for _ in 0..<200 where !detail.canKeepServerVersion {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(detail.canKeepServerVersion)
        return detail
    }
}

/// Short titles keep the rows below them visible, including at AX5. The app tests
/// exercise multi-line titles separately in `TaskDetailTitleWrapTests`.
struct DetailTitle: Sendable {
    /// The task's key, as in its ID `fixture-<language>-<key>`.
    let key: String
    let english: String
    let german: String

    func text(in language: FixtureLanguage) -> String {
        language == .german ? german : english
    }

    /// `Fixtures.SampleTask.longTitle`, at the default text size.
    static let basement = DetailTitle(
        key: Fixtures.SampleTask.longTitle.rawValue, english: "Sort the basement", german: "Keller aufräumen")
    /// `Fixtures.SampleTask.cancelMembership`, at AX5.
    static let gym = DetailTitle(
        key: Fixtures.SampleTask.cancelMembership.rawValue, english: "Gym", german: "Fitness")
    /// `Fixtures.SampleTask.cancelMembership` on iPhone Duo.
    static let cancelGym = DetailTitle(
        key: Fixtures.SampleTask.cancelMembership.rawValue, english: "Cancel the gym", german: "Fitness kündigen")
    /// `Fixtures.SampleTask.libraryBooks`, at the default text size and at AX5.
    static let libraryBooks = DetailTitle(
        key: Fixtures.SampleTask.libraryBooks.rawValue, english: "Return books", german: "Bücher abgeben")
    static let library = DetailTitle(
        key: Fixtures.SampleTask.libraryBooks.rawValue, english: "Library", german: "Bibliothek")
    /// The team sample's `get-quotes`, at the default text size and at AX5.
    static let getQuotes = DetailTitle(key: "get-quotes", english: "Get quotes", german: "Angebote holen")
    static let quotes = DetailTitle(key: "get-quotes", english: "Quotes", german: "Angebote")
    /// `Fixtures.SampleTask.weekendIdeas` (its note is a document, issue #321), at the
    /// default text size and at AX5.
    static let weekendIdeas = DetailTitle(
        key: Fixtures.SampleTask.weekendIdeas.rawValue, english: "Weekend ideas", german: "Ideen fürs Wochenende")
    static let weekend = DetailTitle(
        key: Fixtures.SampleTask.weekendIdeas.rawValue, english: "Weekend", german: "Wochenende")
}

/// A notification centre that allows notifications and holds none, for the settings of the
/// team notifications.
private struct AllowedNotificationCenter: ReminderNotificationCenter {
    func pendingReminders() async -> [PendingReminderNotification] { [] }
    func add(_ requests: [ReminderNotificationRequest]) async {}
    func removePending(_ identifiers: [String]) async {}
    func removeAllReminders() async {}
    func removeDelivered(of task: TaskRef) async {}
    func pendingSnoozes() async -> [SnoozedReminderRequest] { [] }
    func addSnooze(_ request: SnoozedReminderRequest) async {}
    func authorization() async -> ReminderAuthorization { .authorized }
    func isTimeSensitiveTurnedOff() async -> Bool { false }
    func requestAuthorization() async -> Bool { true }
}

/// The styles, widths and appearances the projects' rows are drawn in.
enum ProgressLook: String, CaseIterable, Sendable, CustomTestStringConvertible {
    case clear, color, colorDark, compact, compactNarrow

    var testDescription: String { rawValue }

    var style: SidebarStyle {
        switch self {
        case .clear: .clear
        case .color, .colorDark: .color
        case .compact, .compactNarrow: .compact
        }
    }

    var display: ScreenDisplay {
        switch self {
        case .clear, .color, .colorDark, .compact: .padPortrait
        case .compactNarrow: .duoOpen
        }
    }

    var variant: ScreenVariant {
        switch self {
        case .clear, .color, .compact, .compactNarrow: .light
        case .colorDark: .dark
        }
    }
}

/// Two signed-in servers for the screens that name them. The data in the lists is the test's.
@MainActor
private enum SeveralServers {
    static let accounts: AppAccounts? = {
        guard let session = try? SwitchingFixture.session() else { return nil }
        return AppAccounts.make(fixtures: session)
    }()
}

/// The open server and workspace below the list's title, as in a tab. A body of its own: the
/// workspaces arrive after the screen.
private struct NamedPlace: ViewModifier {
    let lists: TaskLists

    func body(content: Content) -> some View {
        content.environment(
            \.accountPlace,
            AccountPlace(account: nil, accounts: SeveralServers.accounts, workspaces: lists.workspaces))
    }
}

extension View {
    @MainActor
    fileprivate func severalServers() -> some View {
        environment(\.serverAccounts, SeveralServers.accounts)
            .environment(\.serverNavigation, ServerNavigation())
            .environment(\.shellSheets, ShellSheets())
    }
}

/// A tab's root screen as the app shows it: in a navigation stack, with the account
/// button in its bar (in its own colours, as PR #290 draws it) and Quick Add available.
private struct TabRoot<Root: View>: View {
    let quickAdd: QuickAddModel
    @ViewBuilder let root: () -> Root

    init(_ fixture: ScreenFixture, @ViewBuilder root: @escaping () -> Root) {
        quickAdd = fixture.quickAdd()
        self.root = root
    }

    var body: some View {
        NavigationStack {
            root()
                .toolbar {
                    AccountToolbarItem(account: .placeholder, hasSyncProblem: false) {}
                }
        }
        .environment(\.quickAdd, quickAdd)
    }
}

/// A plain screen that presents `sheet` as a sheet, as the app's screens do.
private struct SheetHost<Sheet: View>: View {
    @State private var presented = false
    @ViewBuilder let sheet: () -> Sheet

    var body: some View {
        Color(uiColor: .systemBackground)
            .ignoresSafeArea()
            .sheet(isPresented: $presented, content: sheet)
            .task { presented = true }
    }
}

extension View {
    /// What the app's root gives every screen, on the fixture data: the repository, the
    /// account's first weekday and day start, the accent, the fixed clock, and the
    /// calendar, time zone and locale of the test run. The variant's appearance and text
    /// size are also set on the window (``ScreenWindow``), which sheets inherit.
    @MainActor
    fileprivate func screenContext(_ fixture: ScreenFixture, _ variant: ScreenVariant) -> some View {
        self
            .environment(\.repository, fixture.repository)
            .environment(\.commentAccountID, Fixtures.sampleAccountID)
            .environment(\.accountFirstWeekday, fixture.lists.upcoming.firstWeekday)
            .environment(\.accountDayStartMinutes, fixture.lists.upcoming.dayStartMinutes)
            .environment(\.teamModel, fixture.lists.team)
            .ownAvatar(from: fixture.lists.team)
            .environment(\.fixedNow, Fixtures.referenceDate)
            .environment(\.quickAddFocusesTitle, false)
            .environment(\.sheetFocusesField, false)
            .environment(\.calendar, fixture.calendar)
            .environment(\.timeZone, fixture.calendar.timeZone)
            .environment(\.locale, Locale.current)
            .environment(\.colorScheme, variant.colorScheme)
            .dynamicTypeSize(variant.dynamicTypeSize)
            .appAccent()
    }
}

/// Draws a view in a window of the app's scene, the size of the display it is for
/// (``ScreenDisplay``), once its data has loaded.
@MainActor
enum ScreenWindow {
    /// Time for the screen's tasks to read the fixture data and for a sheet to settle.
    static let settleTime = Duration.seconds(2)

    /// - Parameter redrawsUntilStable: Lay the views out anew and draw again until two
    ///   images in a row are the same, for a screen with a system view that finishes its
    ///   layout late (the When sheet's graphical calendar, whose rows can still change after
    ///   the settle time).
    static func draw(
        _ content: some View, staticLayout: Bool = false, variant: ScreenVariant, display: ScreenDisplay,
        expectedPictures: Int = 0, presentedContentReady: @MainActor () -> Bool = { true },
        redrawsUntilStable: Bool = false
    ) async throws -> UIImage {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        // As the app does in UI tests: sheets appear at once instead of sliding in.
        UIView.setAnimationsEnabled(false)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: display.size)
        window.traitOverrides.userInterfaceStyle = variant.colorScheme == .dark ? .dark : .light
        window.traitOverrides.preferredContentSizeCategory = variant.contentSizeCategory
        if variant.hasIncreasedContrast {
            window.traitOverrides.accessibilityContrast = .high
        }
        if let sizeClasses = display.sizeClasses {
            window.traitOverrides.horizontalSizeClass = sizeClasses.horizontal
            window.traitOverrides.verticalSizeClass = sizeClasses.vertical
        }
        // A newly created controller starts with the device's traits. Attach it first
        // so the split view and navigation stack only lay out for the requested window.
        func install<Screen: View>(_ screen: Screen) async {
            let host = UIHostingController<Screen?>(rootView: nil)
            window.rootViewController = host
            window.makeKeyAndVisible()
            window.layoutIfNeeded()
            await Task.yield()
            host.rootView = screen
        }

        // Only the decoded image branch counts. Initials and placeholders never signal readiness.
        let pictures = SnapshotAvatarVisibility()
        if expectedPictures > 0 {
            await install(content.environment(\.snapshotAvatarVisibility, pictures))
        } else {
            await install(content)
        }
        defer {
            window.rootViewController?.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        // Only immutable fixtures opt in. Sheets, calendars and asynchronous
        // content retain their settling and relayout policies.
        let baseline = ProcessInfo.processInfo.environment["DAYLINE_SNAPSHOT_BASELINE"] == "baseline"
        let checkFrames = staticLayout && !baseline && !redrawsUntilStable
        let deadline = ContinuousClock.now + settleTime
        if !checkFrames { try await Task.sleep(for: settleTime) }
        // Image decoding and observations started by views can outlast the first layout.
        func isReady() -> Bool { pictures.visible >= expectedPictures && presentedContentReady() }
        if !isReady() {
            let deadline = ContinuousClock.now + .seconds(30)
            while !isReady(), ContinuousClock.now < deadline {
                window.layoutIfNeeded()
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(presentedContentReady(), "Presented fixture did not load within 30s (\(variant.rawValue))")
            try #require(
                pictures.visible >= expectedPictures,
                "Expected at least \(expectedPictures) profile pictures, saw \(pictures.visible) (\(variant.rawValue))")
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = true
        // sRGB, 8 bits per channel, as the design-system snapshots. The default on this
        // simulator is extended range: glass highlights then go beyond what the PNG keeps,
        // and the image no longer matches its own reference once read back.
        format.preferredRange = .standard
        func render() -> UIImage {
            window.layoutIfNeeded()
            return UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
                _ = window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
            }
        }
        if checkFrames {
            var previous: Data?
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(150))
                let frame = render()
                guard let pixels = frame.pngData() else { break }
                if previous == pixels { return frame }
                previous = pixels
            }
            if ContinuousClock.now < deadline { try await ContinuousClock().sleep(until: deadline) }
        }
        guard redrawsUntilStable else { return render() }
        // The graphical calendar keeps the row height of the size it first laid out its
        // month in: a page laid out before the sheet had its final size keeps short rows
        // (42 instead of 46 points), however often it is drawn again. Lay every view out
        // anew, at its final size, before each drawing.
        func relayout(_ view: UIView) {
            if let collection = view as? UICollectionView {
                collection.collectionViewLayout.invalidateLayout()
            }
            view.invalidateIntrinsicContentSize()
            view.setNeedsLayout()
            view.subviews.forEach(relayout)
        }
        relayout(window)
        var image = render()
        for _ in 0..<6 {
            try await Task.sleep(for: .milliseconds(500))
            relayout(window)
            let next = render()
            if next.pngData() == image.pngData() { return next }
            image = next
        }
        return image
    }
}
#endif
