import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

/// Issue #299: "Keep Server's Version" on the task detail (what the server refused, with
/// the user's values, then the refused changes removed) and the one-time notice for tasks
/// purged with unsent changes.
@Suite("Refused and purged changes")
@MainActor
struct RefusedChangeTests {
    let calendar = Fixtures.referenceCalendar
    let today = CalendarDay(year: 2026, month: 3, day: 11)

    private func change(_ fields: [String], _ edit: (inout TaskItem) -> Void) -> RejectedChange {
        let current = TaskItem(id: "t", title: "Server title", createdAt: Fixtures.referenceDate)
        var attempted = current
        edit(&attempted)
        return RejectedChange(taskID: "t", reason: "forbidden", fields: fields, current: current, attempted: attempted)
    }

    // MARK: The summary

    @Test("Each refused field becomes one item with the user's value, in the detail's order")
    func taskFields() {
        let refused = change(
            ["priority", "title", "description", "due", "evening", "deadline", "project_id", "section_id", "labels",
             "location", "day_part", "sector", "completed_at", "deleted_at", "position", "parent_id"]
        ) { task in
            task.title = "Buy oat milk"
            task.notes = "The barista kind"
            task.due = .allDay(CalendarDay(year: 2026, month: 3, day: 13))
            task.deadline = CalendarDay(year: 2026, month: 3, day: 20)
            task.priority = 1
            task.projectID = "home"
            task.sectionID = "unknown-section"
            task.labelIDs = ["errands", "gone"]
            task.location = TaskLocation(name: "Corner shop")
            task.dayPart = .afternoon
            task.sector = TimeSector(wireValue: "2026-W12")
            task.completedAt = Fixtures.referenceDate
            task.deletedAt = nil
        }
        let summary = RefusedChangeSummary(
            refused, projects: [Project(id: "home", name: "Home", position: 1)],
            labels: [TaskLabel(id: "errands", name: "Errands")], today: today, calendar: calendar)

        #expect(summary.taskID == "t")
        #expect(summary.reason == "forbidden")
        #expect(
            summary.items == [
                RefusedChangeItem(field: .title, value: .text("Buy oat milk")),
                RefusedChangeItem(field: .notes, value: .text("The barista kind")),
                RefusedChangeItem(field: .when, value: .due(.allDay(CalendarDay(year: 2026, month: 3, day: 13)))),
                RefusedChangeItem(field: .deadline, value: .day(CalendarDay(year: 2026, month: 3, day: 20))),
                RefusedChangeItem(field: .priority, value: .priority(1)),
                RefusedChangeItem(field: .project, value: .text("Home")),
                RefusedChangeItem(field: .section, value: .changed),
                RefusedChangeItem(field: .labels, value: .text("Errands")),
                RefusedChangeItem(field: .location, value: .text("Corner shop")),
                RefusedChangeItem(field: .partOfDay, value: .afternoon),
                RefusedChangeItem(field: .sector, value: .text("2026-W12")),
                RefusedChangeItem(field: .completion, value: .completed(true)),
                RefusedChangeItem(field: .deletion, value: .deleted(false)),
                RefusedChangeItem(field: .placement, value: .changed),
            ])
    }

    @Test("A refused duration has its own row under the time; a removed one says that it changed")
    func estimate() {
        let day = CalendarDay(year: 2026, month: 3, day: 13)
        func items(_ minutes: Int?) -> [RefusedChangeItem] {
            let refused = change(["estimate_minutes", "due"]) { task in
                task.due = .floating(day, hour: 14)
                task.estimateMinutes = minutes
            }
            return RefusedChangeSummary(refused, projects: [], labels: [], today: today, calendar: calendar).items
        }
        let time = RefusedChangeItem(field: .when, value: .due(.floating(day, hour: 14)))
        #expect(items(45) == [time, RefusedChangeItem(field: .when, value: .minutes(45))])
        #expect(items(nil) == [time, RefusedChangeItem(field: .when, value: .changed)])
    }

    @Test("Values that were removed read as none; the plan reads as the When row says it")
    func removedValues() {
        let refused = change(["description", "project_id", "labels", "deadline", "location", "start"]) { task in
            task.notes = nil
            task.start = .someday
        }
        let summary = RefusedChangeSummary(refused, today: today, calendar: calendar)
        #expect(
            summary.items == [
                RefusedChangeItem(field: .notes, value: .none),
                RefusedChangeItem(field: .when, value: .someday),
                RefusedChangeItem(field: .deadline, value: .none),
                RefusedChangeItem(field: .project, value: .none),
                RefusedChangeItem(field: .labels, value: .none),
                RefusedChangeItem(field: .location, value: .none),
            ])
        let evening = change(["evening"]) { task in
            task.due = .allDay(today)
            task.evening = true
        }
        #expect(RefusedChangeSummary(evening, today: today, calendar: calendar).items.map(\.value) == [.thisEvening])
    }

    @Test("A refused new task is one item with its title")
    func newTask() {
        let refused = change(["title", "created_at", "priority", "position"]) { $0.title = "Shared shopping" }
        let summary = RefusedChangeSummary(refused, today: today, calendar: calendar)
        #expect(summary.items == [RefusedChangeItem(field: .newTask, value: .text("Shared shopping"))])
    }

    @Test("Refused reminder changes follow the task's, one item per reminder")
    func reminders() {
        let fireAt = Date(timeIntervalSince1970: 1_773_820_800)
        let reminders = [
            Reminder(id: "arrive", taskID: "t", kind: .arrive, radiusMeters: 1_000),
            Reminder(id: "time", taskID: "t", kind: .absolute, fireAt: fireAt),
            Reminder(id: "removed", taskID: "t", kind: .leave, radiusMeters: 150, deletedAt: Fixtures.referenceDate),
            Reminder(id: "dismissed", taskID: "t", kind: .leave, radiusMeters: 150, dismissedAt: fireAt),
            Reminder(id: "offset", taskID: "t", kind: .relative, offsetMinutes: 15),
        ]
        var refused = change(["title"]) { $0.title = "Mine" }
        refused.attemptedReminders = reminders
        refused.refusedReminderFields = [
            "arrive": ["radius_m"], "time": ["fire_at"], "removed": ["deleted_at"], "dismissed": ["dismissed_at"],
            "offset": ["offset_minutes"],
        ]
        let summary = RefusedChangeSummary(refused, today: today, calendar: calendar)
        #expect(
            summary.items == [
                RefusedChangeItem(field: .title, value: .text("Mine")),
                RefusedChangeItem(field: .reminder, value: .locationReminder(arrive: true, radiusMeters: 1_000)),
                RefusedChangeItem(field: .reminder, value: .reminderTime(fireAt)),
                RefusedChangeItem(field: .reminder, value: .reminderRemoved),
                RefusedChangeItem(field: .reminder, value: .reminderDismissed(true)),
                RefusedChangeItem(field: .reminder, value: .changed),
            ])
    }

    // MARK: The task detail

    @Test("The detail offers Keep Server's Version for a refused change, shows it and clears it")
    func keepServerVersion() async throws {
        let repository = makeDetailRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = lists.detailModel(T.buyMilk.en)
        let detail = Task { await model.run() }
        defer { detail.cancel() }
        #expect(await eventually { model.phase == .loaded })
        #expect(!model.canKeepServerVersion)

        await repository.setFailure(.rejecting(reason: "forbidden"))
        model.titleDraft = "Buy oat milk"
        await model.commitTitle()
        #expect(await eventually { model.canKeepServerVersion })
        #expect(model.task?.title == "Buy milk", "the server's title")

        await model.showRefusedChange(calendar: calendar)
        #expect(model.refusedChange?.reason == "forbidden")
        #expect(model.refusedChange?.items == [RefusedChangeItem(field: .title, value: .text("Buy oat milk"))])
        model.hideRefusedChange()
        #expect(model.refusedChange == nil)
        #expect(model.canKeepServerVersion, "closing keeps the user's value")

        // Keeping the server's version can fail: the sheet stays and says so.
        await repository.setFailure(.throwingOnce(.offline))
        await model.showRefusedChange(calendar: calendar)
        #expect(await !model.keepServerVersion())
        #expect(model.keepServerVersionFailed)
        #expect(model.refusedChange != nil)
        #expect(model.canKeepServerVersion)

        #expect(await model.keepServerVersion())
        #expect(!model.keepServerVersionFailed)
        #expect(model.refusedChange == nil)
        #expect(await eventually { model.task?.syncState == .synced })
        #expect(!model.canKeepServerVersion)
        #expect(try await repository.rejectedChange(of: T.buyMilk.en) == nil)
    }

    @Test("Without anything to list, the summary is empty and keeping the server's version still works")
    func nothingToList() async throws {
        let repository = makeDetailRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = lists.detailModel(T.buyMilk.en)
        let detail = Task { await model.run() }
        defer { detail.cancel() }
        #expect(await eventually { model.phase == .loaded })
        await model.showRefusedChange(calendar: calendar)
        #expect(model.refusedChange?.items == [])
        #expect(await model.keepServerVersion())
    }

    // MARK: The purge notice

    @Test("A task purged with an unsent change shows the notice once, until dismissed")
    func purgeNotice() async throws {
        let repository = makeDetailRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await staysTrue { lists.status.purgeNotice == nil })

        // Without unsent changes: no notice.
        await repository.simulatePurge(of: T.callPlumber.en)
        #expect(await staysTrue { lists.status.purgeNotice == nil })

        await repository.setOffline(true)
        for task in [T.buyMilk, T.waterPlants] {
            let stored = try #require(await repository.allTasks().first { $0.id == task.en })
            var edited = stored
            edited.priority = 1
            try await repository.perform(try #require(Command.update(stored, to: edited)))
            await repository.simulatePurge(of: task.en)
        }
        #expect(await eventually { lists.status.purgeNotice == PurgeNotice(taskCount: 2) })

        await lists.status.dismissPurgeNotice()
        #expect(lists.status.purgeNotice == nil)
        #expect(await staysTrue { lists.status.purgeNotice == nil })
        #expect(PurgeNotice(taskCount: 0) == nil)
    }

    @Test("Shared projects lost in a server restore show one warning until dismissed or back (issue #81)")
    func restoreAccessNotice() async throws {
        let repository = makeDetailRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await staysTrue { lists.status.restoreAccessNotice == nil })

        let first = RestoreAccessNotice(id: UUID())
        await repository.simulateRestoreAccessLoss(first)
        #expect(await eventually { lists.status.restoreAccessNotice == first })
        await lists.status.dismissRestoreAccessNotice(first)
        #expect(lists.status.restoreAccessNotice == nil)
        #expect(await staysTrue { lists.status.restoreAccessNotice == nil })

        // A tap on the first one, late, does not dismiss the one that came after it.
        let second = RestoreAccessNotice(id: UUID())
        await repository.simulateRestoreAccessLoss(second)
        #expect(await eventually { lists.status.restoreAccessNotice == second })
        await lists.status.dismissRestoreAccessNotice(first)
        #expect(await staysTrue { lists.status.restoreAccessNotice == second })

        await repository.simulateRestoreAccessLoss(nil)
        #expect(await eventually { lists.status.restoreAccessNotice == nil })
    }

    @Test("A stopped move between shared projects shows one notice until dismissed (issue #81)")
    func stoppedMoveNotice() async throws {
        let repository = makeDetailRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await staysTrue { lists.status.stoppedMoveNotice == nil })

        let first = StoppedMoveNotice(id: UUID())
        await repository.simulateStoppedMove(first)
        #expect(await eventually { lists.status.stoppedMoveNotice == first })
        #expect(lists.status.restoreAccessNotice == nil)
        await lists.status.dismissStoppedMoveNotice(first)
        #expect(lists.status.stoppedMoveNotice == nil)
        #expect(await staysTrue { lists.status.stoppedMoveNotice == nil })

        // A tap on the first one, late, does not dismiss the one that came after it.
        let second = StoppedMoveNotice(id: UUID())
        await repository.simulateStoppedMove(second)
        #expect(await eventually { lists.status.stoppedMoveNotice == second })
        await lists.status.dismissStoppedMoveNotice(first)
        #expect(await staysTrue { lists.status.stoppedMoveNotice == second })
    }

    // MARK: Refused changes to projects, sections and labels (issue #26)

    /// Two shared projects: the account administers one and only views the other.
    private func makeTeamRepository() -> FixtureRepository {
        FixtureRepository(
            projects: [
                Project(id: "renovation", name: "Renovation", position: 1),
                Project(id: "calendar", name: "Family calendar", position: 2),
            ],
            calendar: Fixtures.referenceCalendar, now: { Fixtures.referenceDate },
            team: Team(
                me: "u-me",
                memberships: [
                    ProjectMembership(projectID: "renovation", role: .admin),
                    ProjectMembership(projectID: "calendar", role: .viewer),
                ]))
    }

    @Test("A refused project change shows a notice until it is discarded")
    func structureNotice() async {
        let repository = makeTeamRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await staysTrue { lists.status.refusedStructureChanges.isEmpty })

        let change = RefusedStructureChange(
            id: "c1", kind: .project, entityID: "renovation", currentName: "Renovation", projectID: "renovation",
            reason: "invalid", name: "Attic")
        await repository.simulateRefusal(change)
        #expect(await eventually { lists.status.refusedStructureChanges == [change] })

        await lists.status.dismissRefusedStructureChange(change)
        #expect(lists.status.refusedStructureChanges.isEmpty)
        #expect(await staysTrue { lists.status.refusedStructureChanges.isEmpty })
    }

    @Test("A refused change is entered again only while the current role allows it")
    func structureCorrection() async {
        let repository = makeTeamRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await eventually { lists.structure.rights(of: "calendar").isShared })

        // A viewer: the name can be read and copied, not entered again. Nothing is queued.
        let viewed = RefusedStructureChange(
            id: "c1", kind: .project, entityID: "calendar", currentName: "Family calendar", projectID: "calendar",
            reason: "forbidden", name: "Family")
        await repository.simulateRefusal(viewed)
        #expect(await eventually { lists.status.refusedStructureChanges == [viewed] })
        #expect(!lists.structure.canCorrect(viewed))
        #expect(await lists.structure.correct(viewed, name: "Family") == .notAllowed)
        #expect(lists.undo.toast == nil)
        #expect(await staysTrue { lists.status.refusedStructureChanges == [viewed] })
        await lists.status.dismissRefusedStructureChange(viewed)

        // An admin: a new change with Undo, and the refused one is discarded.
        let allowed = RefusedStructureChange(
            id: "c2", kind: .project, entityID: "renovation", currentName: "Renovation", projectID: "renovation",
            reason: "invalid", name: "Attic")
        await repository.simulateRefusal(allowed)
        #expect(await eventually { lists.status.refusedStructureChanges == [allowed] })
        #expect(lists.structure.canCorrect(allowed))
        // An empty name is said and changes nothing.
        #expect(await lists.structure.correct(allowed, name: "  ") == .emptyName)
        #expect(lists.status.refusedStructureChanges == [allowed])
        #expect(await lists.structure.correct(allowed, name: "Loft") == nil)
        #expect(lists.undo.toast?.action == .structure(StructureUndo(.project, .changed, name: "Loft")))
        let renamed = await repository.projectsSnapshot().first(where: { $0.id == "renovation" })
        #expect(renamed?.name == "Loft")
        #expect(await eventually { lists.status.refusedStructureChanges.isEmpty })
    }

    @Test("Only a name or a colour of an item the server has can be entered again")
    func structureCorrectionRules() {
        func change(
            _ kind: RefusedStructureChange.Kind, name: String? = "Entered", color: String? = nil, isNew: Bool = false
        ) -> RefusedStructureChange {
            RefusedStructureChange(
                id: "c", kind: kind, entityID: "x", currentName: "Stored", reason: "forbidden", name: name,
                color: color, isNew: isNew)
        }
        let viewer = ProjectRights(role: "viewer", isShared: true)
        let editor = ProjectRights(role: "editor", isShared: true)
        #expect(change(.project).canCorrect(with: .personal))
        #expect(!change(.project).canCorrect(with: editor), "Only owners and admins rename a project")
        #expect(change(.section).canCorrect(with: editor))
        #expect(!change(.section).canCorrect(with: viewer))
        #expect(!change(.section).canCorrect(with: .archived))
        #expect(change(.label).canCorrect(with: .personal))
        // A move or a deletion has no value to enter; a refused new item is not on the server.
        #expect(!change(.project, name: nil).canCorrect(with: .personal))
        #expect(change(.project, name: nil, color: "#ef4444").canCorrect(with: .personal))
        #expect(!change(.section, name: nil, color: "#ef4444").canCorrect(with: .personal))
        #expect(!change(.label, isNew: true).canCorrect(with: .personal))
    }
}
