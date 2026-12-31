import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Issue #93 (location reminders, part 2): the Where row and editor, and adding and
/// changing location reminders in the task detail. English sample data at the reference
/// date; the "server's" place search is the fixtures' invented catalogue.
@Suite("Task detail: Where and location reminders")
@MainActor
struct LocationEditingModelTests {
    init() async { await rushIsOver() }

    let repository = makeDetailRepository()
    let calendar = Fixtures.referenceCalendar

    private func open(_ task: T, lists: TaskLists) -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(task.en)
        return (model, Task { await model.run() })
    }

    private func editor() async -> (LocationEditorModel, Task<Void, Never>) {
        await repository.setPlaceSearchCatalog(Fixtures.placeSearchCatalog(.english))
        let model = LocationEditorModel(repository: repository, language: "en", sleep: { _ in })
        return (model, Task { await model.run() })
    }

    private func place(_ key: Fixtures.SamplePlace) -> PlaceID { key.id(.english) }

    // MARK: Where row

    @Test("The Where row shows a linked place's current values, a typed name, or None")
    func whereRow() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (gym, gymRun) = open(.cancelMembership, lists: lists)
        defer { gymRun.cancel() }
        let (passport, passportRun) = open(.renewPassport, lists: lists)
        defer { passportRun.cancel() }
        let (milk, milkRun) = open(.buyMilk, lists: lists)
        defer { milkRun.cancel() }
        #expect(
            await eventually {
                gym.rows(calendar: calendar)?.location.title == "Gym"
                    && passport.rows(calendar: calendar)?.location.title == "Town hall"
                    && milk.rows(calendar: calendar)?.location == TaskDetailWhere.none
            })
        guard case let .location(shown)? = gym.rows(calendar: calendar)?.location else {
            Issue.record("the gym task has a location")
            return
        }
        #expect(shown.subtitle == "5 Sample Road, Sampletown")
        #expect(shown.isSaved)
        #expect(shown.coordinate != nil)
        #expect(gym.rows(calendar: calendar)?.reminders.availability == .available)
        #expect(passport.rows(calendar: calendar)?.reminders.availability == .needsPoint)
        #expect(milk.rows(calendar: calendar)?.reminders.availability == .needsPoint)
    }

    @Test("An encrypted location reads as encrypted and cannot be edited")
    func encrypted() {
        var task = TaskItem(id: "t", title: "Task", createdAt: Fixtures.referenceDate)
        task.location = .encrypted("enc:v1:abc")
        #expect(TaskDetailWhere(task: task, places: []) == .encrypted)
        #expect(!task.canEditLocation)
        task.location = .unreadable(.object(["zoom": .number(3)]))
        #expect(TaskDetailWhere(task: task, places: []) == .unreadable)
    }

    // MARK: Setting a location

    @Test("A typed name, a search result and a saved place each set the location in one undo step")
    func setLocation() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && !detail.savedPlaceOptions.isEmpty })

        await detail.setLocation(TaskLocation.bounded(name: " Garage "))
        #expect(await repository.task(T.buyMilk.en)?.location == TaskLocation(name: "Garage"))
        #expect(lists.undo.toast?.action == .locationChanged)
        #expect(await eventually { detail.rows(calendar: calendar)?.location.title == "Garage" })

        let result = Fixtures.placeSearchCatalog(.english)[0]
        await detail.setLocation(result.location)
        #expect(await repository.task(T.buyMilk.en)?.location?.coordinate == result.coordinate)
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.availability == .available })

        let postOffice = try #require(detail.savedPlaceOptions.first { $0.id == place(.postOffice) })
        await detail.linkPlace(postOffice)
        #expect(await repository.task(T.buyMilk.en)?.location?.placeID == place(.postOffice))
        #expect(!detail.savedPlaceOptions.contains { $0.id == place(.oldFlat) }, "deleted places are not offered")

        await detail.setLocation(nil)
        #expect(await repository.task(T.buyMilk.en)?.location == nil)
        #expect(lists.undo.toast?.action == .locationRemoved)
        await lists.undo.undo()
        #expect(await eventually { detail.task?.location?.placeID == place(.postOffice) })
    }

    // MARK: Editor

    @Test("Use “…” comes first; typed coordinates are offered instead and not searched")
    func typedChoices() async {
        let (model, run) = await editor()
        defer { run.cancel() }
        model.query = "  Garage "
        #expect(model.typedName == TaskLocation(name: "Garage"))
        #expect(model.typedCoordinate == nil)
        model.query = "45.4642, 9.19"
        #expect(model.typedName == nil)
        #expect(model.typedCoordinate == Coordinate(latitude: 45.4642, longitude: 9.19))
        #expect(model.phase == .idle)
        #expect(await repository.searchedPlaceQueries.isEmpty)
        model.query = ""
        #expect(model.typedName == nil)
    }

    @Test("The search waits for three characters and asks the server once typing pauses")
    func search() async {
        let (model, run) = await editor()
        defer { run.cancel() }
        model.query = "Po"
        #expect(model.phase == .idle)
        model.query = "Post"
        await model.waitForSearch()
        guard case let .results(results) = model.phase else {
            Issue.record("expected results, got \(model.phase)")
            return
        }
        #expect(results.map(\.name) == ["Post office", "Post office Market Square"])
        #expect(await repository.searchedPlaceQueries == ["Post"])
        model.query = "Nowhere at all"
        await model.waitForSearch()
        #expect(model.phase == .noResults)
        // The server refuses more than 200 characters: such a text is not sent.
        model.query = String(repeating: "a", count: LocationEditorModel.maximumQueryLength + 1)
        await model.waitForSearch()
        #expect(model.phase == .idle)
        #expect(await repository.searchedPlaceQueries == ["Post", "Nowhere at all"])
        #expect(model.typedName?.name?.utf16.count == TaskLocation.nameLimit)
    }

    @Test("Saved locations are filtered by name or address; deleted and encrypted ones are left out")
    func savedPlaces() async {
        let (model, run) = await editor()
        defer { run.cancel() }
        #expect(await eventually { model.savedPlaces.count == 3 })
        model.query = "sample road"
        #expect(model.savedPlaces.map(\.name) == ["Gym"])
        model.query = "office"
        #expect(model.savedPlaces.map(\.name) == ["Post office", "Office"])
    }

    @Test("Maps off, offline, provider down and too many searches are said, never hidden")
    func failures() async {
        let (model, run) = await editor()
        defer { run.cancel() }
        await repository.setOffline(true)
        model.query = "Post"
        await model.waitForSearch()
        #expect(model.phase == .failed(.connection(.offline)))
        await repository.setOffline(false)

        await repository.setPlaceSearchFailure(.providerUnavailable)
        await model.submit()
        #expect(model.phase == .failed(.providerUnavailable))
        await repository.setPlaceSearchFailure(.rateLimited)
        await model.submit()
        #expect(model.phase == .failed(.rateLimited))
        await repository.setPlaceSearchFailure(nil)

        await repository.setShowsMaps(false)
        #expect(await eventually { !model.mapsOn })
        model.query = "Post office"
        #expect(model.phase == .idle, "nothing is searched with maps off")
        #expect(model.typedName == TaskLocation(name: "Post office"), "a typed name still works")
        #expect(await repository.searchedPlaceQueries == ["Post", "Post"], "offline and maps off send nothing")
    }

    // MARK: Location reminders

    @Test("Add, change, arm again and remove a location reminder; each is one undo step")
    func reminders() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.libraryBooks, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.count == 1 })

        var draft = LocationReminderDraft(kind: .arrive)
        draft.setRadius(300)
        await detail.addLocationReminder(draft)
        #expect(lists.undo.toast?.action == .reminderAdded)
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.count == 2 })
        let added = try #require(detail.reminders.first { $0.kind == .arrive })
        #expect(added.radiusMeters == 300)
        #expect(detail.rows(calendar: calendar)?.reminders.location.last?.state == .armed)

        draft.kind = .leave
        draft.setRadius(1_000)
        await detail.changeLocationReminder(added.id, to: draft)
        #expect(lists.undo.toast?.action == .reminderChanged)
        #expect(await eventually { detail.reminders.first { $0.id == added.id }?.radiusMeters == 1_000 })

        await detail.removeReminder(added.id)
        #expect(lists.undo.toast?.action == .reminderRemoved)
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.count == 1 })
        await lists.undo.undo()
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.count == 2 })
    }

    @Test("A screen pushed over the detail keeps following the task's reminders (issue #396)")
    func pushedScreenFollowsReminders() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        // The detail's own run, then the pushed Location Reminders screen's, which
        // overlaps it; the detail's ends when the pushed screen covers it.
        let (detail, detailRun) = open(.libraryBooks, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.count == 1 })
        let pushedRun = Task { await detail.run() }
        defer { pushedRun.cancel() }
        try? await Task.sleep(for: .milliseconds(20))
        detailRun.cancel()
        await detailRun.value

        // Another device changes the reminder: here, a second model on the same data.
        let (other, otherRun) = open(.libraryBooks, lists: lists)
        defer { otherRun.cancel() }
        #expect(await eventually { other.reminders.count == 1 })
        let reminder = try #require(other.reminders.first)
        var draft = LocationReminderDraft(editing: reminder)
        draft.kind = reminder.kind == .leave ? .arrive : .leave
        draft.setRadius(1_000)
        await other.changeLocationReminder(reminder.id, to: draft)

        let direction: TaskDetailLocationReminder.Direction = draft.kind == .leave ? .leave : .arrive
        #expect(
            await eventually {
                let shown = detail.rows(calendar: calendar)?.reminders.location.first
                return shown?.radiusMeters == 1_000 && shown?.direction == direction
            })

        // Back on the detail: its run starts again and the pushed screen's ends.
        let backRun = Task { await detail.run() }
        defer { backRun.cancel() }
        try? await Task.sleep(for: .milliseconds(20))
        pushedRun.cancel()
        await pushedRun.value
        draft.setRadius(300)
        await other.changeLocationReminder(reminder.id, to: draft)
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.first?.radiusMeters == 300 })
    }

    @Test("A dismissed reminder offers Arm Again; arming it clears dismissed_at")
    func armAgain() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.expenseReport, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.rows(calendar: calendar)?.reminders.location.first?.state == .dismissed })
        let row = try #require(detail.rows(calendar: calendar)?.reminders.location.first)
        #expect(row.canArmAgain)
        #expect(row.canEdit)
        await detail.armAgain(row.id)
        #expect(lists.undo.toast?.action == .reminderArmedAgain)
        #expect(await eventually { detail.reminders.first?.isDismissed == false })
        // The office has no point: armed again, but not watched until it has one.
        #expect(detail.rows(calendar: calendar)?.reminders.location.first?.state == .noPoint)
        #expect(detail.rows(calendar: calendar)?.reminders.availability == .needsPoint)
    }

    @Test("Every key the editors use has a place in the detail's catalogue list")
    func keys() {
        for key in LocationEditorText.localizationKeys {
            #expect(TaskDetailRows.localizationKeys.contains(key), "\(key)")
        }
        for action in [
            UndoAction.locationChanged, .locationRemoved, .reminderAdded, .reminderChanged, .reminderArmedAgain,
            .reminderRemoved,
        ] {
            let text = UndoActionText(action)
            #expect(text.table == "TaskDetail")
            #expect(TaskDetailRows.localizationKeys.contains(text.key))
        }
    }
}
