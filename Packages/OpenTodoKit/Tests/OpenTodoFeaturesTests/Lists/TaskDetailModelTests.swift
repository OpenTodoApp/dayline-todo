import Foundation
import Testing
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

@Suite("Task detail")
@MainActor
struct TaskDetailModelTests {
    let repository = makeRepository()

    init() async { await rushIsOver() }

    /// A running detail model for `task`, opened without a list snapshot (like a
    /// restored route).
    private func open(_ task: T, lists: TaskLists) -> (TaskDetailModel, Task<Void, Never>) {
        let model = lists.detailModel(task.en)
        return (model, Task { await model.run() })
    }

    @Test("Finds a task in any list, including projects without a due date")
    func findsTask() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.labelBoxes, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.task?.title == "Label the boxes")
        #expect(detail.titleDraft == "Label the boxes")
        #expect(await eventually { detail.projectName == "Home" })
        #expect(detail.projectOptions.count == 4)
    }

    @Test("A completed task opens (issue #136); an unknown one is missing, and so is one deleted meanwhile")
    func missing() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (completed, completedRun) = open(.waterPlants, lists: lists)
        defer { completedRun.cancel() }
        #expect(await eventually { completed.phase == .loaded })
        #expect(completed.task?.isCompleted == true)

        let unknown = lists.detailModel("no-such-task")
        let unknownRun = Task { await unknown.run() }
        defer { unknownRun.cancel() }
        #expect(await eventually { unknown.phase == .missing })

        let (deleted, deletedRun) = open(.buyMilk, lists: lists)
        defer { deletedRun.cancel() }
        #expect(await eventually { deleted.phase == .loaded })
        let milk = try #require(await repository.task(T.buyMilk.en))
        try await repository.perform(.delete(milk))
        #expect(await eventually { deleted.phase == .missing })
    }

    @Test("Editing the title saves immediately and undo restores it, draft included")
    func titleEditAndUndo() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        detail.titleDraft = "  Buy oat milk\n"
        await detail.commitTitle()
        #expect(await repository.task(T.buyMilk.en)?.title == "Buy oat milk")
        #expect(detail.titleDraft == "Buy oat milk")
        #expect(lists.undo.toast?.action == .retitled)

        await lists.undo.undo()
        #expect(await repository.task(T.buyMilk.en)?.title == "Buy milk")
        #expect(await eventually { detail.titleDraft == "Buy milk" && detail.task?.title == "Buy milk" })
    }

    /// The steps of the UI test `TaskDetailTests` at model level: When, then Priority, then
    /// one Undo. Each edit is its own undo step and writes only its own field, so undoing
    /// the priority leaves the date, also when the two edits follow each other at once
    /// (before the first has come back on the task's stream).
    @Test("Undo after When and Priority reverts only the priority")
    func undoRevertsOnlyTheLastOfTwoEdits() async throws {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.onboardingGuide, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let before = try #require(await repository.task(T.onboardingGuide.en))
        #expect(before.due == nil && before.priority == TaskItem.defaultPriority)
        let tomorrow = Due.allDay(CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar).adding(days: 1))

        await detail.applyWhen(.tomorrow, calendar: Fixtures.referenceCalendar)
        await detail.setPriority(1)
        let edited = try #require(await repository.task(T.onboardingGuide.en))
        #expect(edited.due == tomorrow && edited.priority == 1)

        await lists.undo.undo()
        let undone = try #require(await repository.task(T.onboardingGuide.en))
        #expect(undone.priority == TaskItem.defaultPriority, "Undo removes the priority again")
        #expect(undone.due == tomorrow, "Undo reverted only the priority")
        #expect(await eventually { detail.task?.priority == TaskItem.defaultPriority && detail.task?.due == tomorrow })
        #expect(await staysTrue { detail.task?.due == tomorrow }, "the detail keeps showing Tomorrow")
    }

    @Test("Committing the same title twice at once saves it once, so one undo reverts it")
    func concurrentCommits() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        await repository.setOffline(true)  // Keeps every command in the outbox.

        detail.titleDraft = "Buy oat milk"
        async let first: Void = detail.commitTitle()
        async let second: Void = detail.commitTitle()
        _ = await (first, second)
        #expect(await repository.pendingCommands().count == 1)
        await lists.undo.undo()
        #expect(await repository.task(T.buyMilk.en)?.title == "Buy milk")
    }

    @Test("A blank title is never saved")
    func blankTitle() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        detail.titleDraft = " \n "
        await detail.commitTitle()
        #expect(detail.titleDraft == "Buy milk")
        #expect(lists.undo.toast == nil)
        #expect(await repository.pendingCommands().isEmpty)
    }

    @Test("Notes save immediately; blank notes become no notes")
    func notes() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.weekendIdeas, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.notesDraft.hasPrefix("Picnic"))

        detail.notesDraft = "   "
        await detail.commitNotes()
        #expect(await repository.task(T.weekendIdeas.en)?.notes == nil)
        #expect(lists.undo.toast?.action == .notesChanged)

        await lists.undo.undo()
        #expect(await eventually { detail.notesDraft.hasPrefix("Picnic") })
    }

    @Test("A due date that takes the task out of every list still shows, and undo brings it back")
    func dueDateLeavingAllLists() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let nextWeek = CalendarDay(year: 2026, month: 3, day: 18)

        await detail.setDueDay(nextWeek, calendar: Fixtures.referenceCalendar)
        #expect(detail.task?.due == .allDay(nextWeek))
        #expect(await eventually { !lists.inbox.tasks.contains { $0.id == T.buyMilk.en } })
        #expect(await staysTrue { detail.task?.due == .allDay(nextWeek) })
        #expect(lists.undo.toast?.action == .dueChanged)

        await lists.undo.undo()
        #expect(await eventually { detail.task?.due == nil })
        #expect(await eventually { lists.inbox.tasks.contains { $0.id == T.buyMilk.en } })
    }

    @Test("Changing the day keeps the time and zone as the viewer sees them; removing the due date clears it")
    func dueKeepsTime() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.tokyoCall, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        let day = CalendarDay(year: 2026, month: 3, day: 20)

        // 06:00 in Tokyo is 22:00 the evening before in Berlin, where the viewer picks the day.
        await detail.setDueDay(day, calendar: Fixtures.referenceCalendar)
        let due = await repository.task(T.tokyoCall.en)?.due
        #expect(due?.local(in: Fixtures.referenceCalendar).date == day)
        #expect(due?.date == day.adding(days: 1))
        #expect(due?.time == WallTime(hour: 6))
        #expect(due?.timeZoneIdentifier == "Asia/Tokyo")

        await detail.setDueDay(nil, calendar: Fixtures.referenceCalendar)
        #expect(await repository.task(T.tokyoCall.en)?.due == nil)
    }

    @Test("Moving to a project saves immediately and is undoable")
    func moveToProject() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && lists.projects.hasLoaded })

        await detail.moveToProject(P.work.en)
        #expect(await repository.task(T.buyMilk.en)?.projectID == P.work.en)
        #expect(lists.undo.toast?.action == .moved(projectName: "Work"))
        #expect(await eventually { detail.projectName == "Work" })

        await detail.moveToProject(P.work.en)  // Already there: nothing to do.
        await lists.undo.undo()
        #expect(await eventually { detail.task?.projectID == nil })
    }

    @Test("Completing in the detail keeps the task on screen; undo reopens it")
    func completeInDetail() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.callPlumber, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        await detail.toggleCompletion()
        #expect(detail.task?.isCompleted == true)
        #expect(lists.undo.completionFeedbackCount == 0)
        #expect(await staysTrue { detail.phase == .loaded && detail.task?.isCompleted == true })

        await detail.toggleCompletion()
        #expect(await eventually { detail.task?.isCompleted == false })
        #expect(lists.undo.toast?.action == .reopened(title: detail.task?.title ?? ""))
    }

    @Test("Unsaved edits are not overwritten by updates from elsewhere")
    func unsavedDraftSurvivesUpdates() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        detail.titleDraft = "Buy milk and br"

        let task = await repository.task(T.buyMilk.en)!
        var edited = task
        edited.title = "Buy milk (changed on the Mac)"
        _ = try? await repository.perform(Command.update(task, to: edited)!)

        #expect(await eventually { detail.task?.title == "Buy milk (changed on the Mac)" })
        #expect(detail.titleDraft == "Buy milk and br")
    }

    @Test("A failed save keeps the typed text, and Retry stores it")
    func failedSaveKeepsInput() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.buyMilk, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        await repository.setFailure(.throwing(.contract()))

        detail.titleDraft = "Buy oat milk"
        await detail.commitTitle()
        #expect(lists.undo.failure?.reason == .error(.contract()))
        #expect(detail.titleDraft == "Buy oat milk")
        #expect(await repository.task(T.buyMilk.en)?.title == "Buy milk")

        await repository.setFailure(nil)
        await lists.undo.retry()
        #expect(await repository.task(T.buyMilk.en)?.title == "Buy oat milk")
        #expect(await eventually { detail.task?.title == "Buy oat milk" })
        #expect(detail.titleDraft == "Buy oat milk")
    }

    @Test("A rejected change shows the server's value and the refusal")
    func rejected() async {
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let (detail, detailRun) = open(.onboardingGuide, lists: lists)
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        await repository.setFailure(.rejecting(reason: "forbidden"))

        detail.titleDraft = "Skim the onboarding guide"
        await detail.commitTitle()
        #expect(await eventually { detail.task?.syncState == .rejected(reason: "forbidden") })
        #expect(detail.task?.title == "Read the onboarding guide")
    }
}
