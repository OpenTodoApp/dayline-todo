import Foundation
import Synchronization
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let home = P.home.en
private let parent = T.longTitle.en
private let boxes = T.labelBoxes.en
private let now = Fixtures.referenceDate

/// A repository clock that moves on by one second each time it is read.
private final class TickingClock: Sendable {
    private let date = Mutex(Fixtures.referenceDate)

    func now() -> Date {
        date.withLock { date in
            date = date.addingTimeInterval(1)
            return date
        }
    }
}

/// The sample data (`longTitle` in Home with its subtask `labelBoxes`), plus `extra` tasks.
private func makeTreeRepository(
    _ extra: [TaskItem] = [], now clock: @escaping @Sendable () -> Date = { now }, keepsOpenSubtasks: Bool = false
) -> FixtureRepository {
    let data = Fixtures.sample(.english)
    return FixtureRepository(
        projects: data.projects, tasks: data.tasks + extra, calendar: Fixtures.referenceCalendar, now: clock,
        keepsOpenSubtasks: keepsOpenSubtasks)
}

private func subtask(_ id: TaskID, of parentID: TaskID = parent, project: ProjectID? = home) -> TaskItem {
    TaskItem(id: id, title: id.rawValue, projectID: project, parentID: parentID, createdAt: now, position: 9_000)
}

/// Task trees, part 2 (issue #148): the Delete action with one `deleted_at` per subtree,
/// the "Complete the parent too?" offer of the lists, and the Watch's completions.
@Suite("Task trees: delete, the parent offer and Watch completions")
@MainActor
struct TaskTreesTests {
    init() async { await rushIsOver() }

    // MARK: Delete

    @Test("Delete gives the whole subtree one deleted_at, the time of the action, however long the writes take")
    func deleteOneTime() async throws {
        let clock = TickingClock()
        let repository = makeTreeRepository([subtask("tape", of: boxes)], now: { clock.now() })
        let lists = TaskLists(
            repository: repository, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
        let task = try #require(await repository.task(parent) as TaskItem?)

        #expect(await lists.delete(task))
        for id in [parent, boxes, "tape"] {
            #expect(await repository.task(id)?.deletedAt == now, "\(id)")
        }
        #expect(lists.undo.toast?.action == .deleted(title: task.title))

        await lists.undo.undo()
        #expect(await repository.task("tape")?.isDeleted == false)
        #expect(lists.undo.toast == nil)
    }

    @Test("The detail's Delete deletes the task with its subtree in one step; the detail then shows it missing")
    func detailDelete() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let detail = lists.detailModel(parent)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })

        #expect(await detail.delete())
        #expect(await repository.task(boxes)?.deletedAt == now)
        #expect(await eventually { detail.phase == .missing })
        let toast = try #require(lists.undo.toast)
        #expect(toast.action == .deleted(title: try #require(detail.task).title))
        await lists.undo.undo()
        #expect(await eventually { detail.phase == .loaded })
        #expect(await repository.task(boxes)?.isDeleted == false)
    }

    @Test("An occurrence record can't be deleted: Delete is refused and nothing changes")
    func occurrenceRefused() async throws {
        var record = TaskItem(id: "record", title: "Record", projectID: home, createdAt: now, position: 1)
        record.serverFacts.seriesID = "series"
        let repository = makeTreeRepository([record])
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(record.canDelete == false)
        #expect(await lists.delete(record) == false)
        #expect(await repository.task("record")?.isDeleted == false)
        #expect(lists.undo.failure?.canRetry == false)
    }

    // MARK: Complete the parent too?

    @Test("Completing the last open subtask from a list offers the parent; Complete completes it")
    func offerComplete() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let subtask = try #require(await repository.task(boxes) as TaskItem?)

        #expect(await lists.toggleCompletionFromRow(subtask))
        let offer = try #require(lists.parentOffer.offer)
        #expect(offer.parent.id == parent)
        #expect(offer.subtaskID == boxes)
        #expect(await repository.task(parent)?.isCompleted == false, "Never completed automatically")

        #expect(await lists.parentOffer.complete())
        #expect(lists.parentOffer.offer == nil)
        #expect(await repository.task(parent)?.completedAt == now)
        // The parent follows its subtask at once, so the two are one undo step (issue #410).
        #expect(lists.undo.toast?.action == .completedTasks(count: 2))
        #expect(lists.undo.completionFeedbackCount == 2, "The list's haptic for each completion")

        await lists.undo.undo()
        #expect(await repository.task(parent)?.isCompleted == false)
        #expect(await repository.task(boxes)?.isCompleted == false)
    }

    @Test("Keep Open leaves the parent open")
    func offerKeepOpen() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let model = lists.projectModel(home)
        await model.toggleCompletion(of: try #require(await repository.task(boxes) as TaskItem?))
        #expect(lists.parentOffer.offer?.parent.id == parent, "The project list offers it too")

        lists.parentOffer.keepOpen()
        #expect(lists.parentOffer.offer == nil)
        #expect(await staysTrue { lists.parentOffer.offer == nil })
        #expect(await repository.task(parent)?.isCompleted == false)
    }

    @Test("The offer goes away when the subtask is reopened (Undo) or the parent is completed elsewhere")
    func offerWithdrawn() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(boxes) as TaskItem?)))
        #expect(lists.parentOffer.offer != nil)
        await lists.undo.undo()
        #expect(await eventually { lists.parentOffer.offer == nil }, "Undo reopens the subtask")

        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(boxes) as TaskItem?)))
        #expect(lists.parentOffer.offer != nil)
        // Another device completes the parent.
        let stored = try #require(await repository.task(parent) as TaskItem?)
        try await repository.perform(.complete(stored, at: now))
        #expect(await eventually { lists.parentOffer.offer == nil }, "Completed elsewhere")
    }

    @Test("No offer while another subtask is open, from the detail, for an orphan or a repeating parent")
    func noOffer() async throws {
        var series = TaskItem(id: "series", title: "Series", projectID: home, createdAt: now, position: 1)
        series.due = .allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
        series.serverFacts.recurrence = "every day"
        let repository = makeTreeRepository([
            subtask("second"), subtask("orphan", project: P.work.en), subtask("of-series", of: "series"), series,
        ])
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }

        // `second` is still open.
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(boxes) as TaskItem?)))
        #expect(lists.parentOffer.offer == nil)
        // An orphan in another project is not in the parent's tree.
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task("orphan") as TaskItem?)))
        #expect(lists.parentOffer.offer == nil)
        // A repeating parent is not offered: completing it only moves it to its next date.
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task("of-series") as TaskItem?)))
        #expect(lists.parentOffer.offer == nil)

        // The detail's checklist shows the parent right there: no offer.
        let detail = lists.detailModel(parent)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.subtasks.contains { $0.id == "second" } })
        await detail.toggleSubtask(try #require(detail.subtasks.first { $0.id == "second" }))
        #expect(await repository.task("second")?.isCompleted == true)
        #expect(await staysTrue { lists.parentOffer.offer == nil })
    }

    @Test("A repeating subtask that moves on to its next date stays open: no offer; one whose series ends offers")
    func repeatingSubtask() async throws {
        var series = subtask("series")
        series.due = .allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
        series.serverFacts.recurrence = "every day"
        let repository = makeTreeRepository([series])
        let today = try #require(series.due?.date)
        await repository.setOccurrenceDates([today.adding(days: 1)], of: "series")
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(boxes) as TaskItem?)))
        #expect(lists.parentOffer.offer == nil, "The series is still open")

        // Its occurrence is completed and the series moves on: still an open subtask.
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task("series") as TaskItem?)))
        #expect(await repository.task("series")?.isCompleted == false)
        #expect(lists.parentOffer.offer == nil, "Not even for a moment")
        #expect(await staysTrue { lists.parentOffer.offer == nil })

        // Its last occurrence: the series ends, completed, and the parent is offered.
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task("series") as TaskItem?)))
        #expect(await repository.task("series")?.isCompleted == true)
        #expect(lists.parentOffer.offer?.parent.id == parent)
    }

    @Test("Completing the offered parent offers its own parent next, when that was the last open subtask")
    func offerChains() async throws {
        let repository = makeTreeRepository([subtask("tape", of: boxes)])
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task("tape") as TaskItem?)))
        #expect(lists.parentOffer.offer?.parent.id == boxes)
        #expect(await lists.parentOffer.complete())
        #expect(lists.parentOffer.offer?.parent.id == parent)
    }

    // MARK: Watch

    @Test("A completion from the Watch completes the open subtree with its time and keeps the Watch's command ID")
    func watchCascade() async throws {
        var done = subtask("done", of: boxes)
        done.completedAt = now.addingTimeInterval(-3_600)
        let repository = makeTreeRepository([subtask("tape", of: boxes), done])
        let issued = now.addingTimeInterval(-60)

        let id = try await CompletionCascade.perform(
            .complete(id: "watch-1", taskID: parent, completedAt: issued), on: repository)
        #expect(id == "watch-1")
        #expect(await repository.task(parent)?.completedAt == issued)
        #expect(await repository.task(boxes)?.completedAt == issued)
        #expect(await repository.task("tape")?.completedAt == issued)
        #expect(await repository.task("done")?.completedAt == done.completedAt, "Already completed: untouched")

        // Reopening from the Watch reopens only the task.
        try await CompletionCascade.perform(
            .uncomplete(id: "watch-2", taskID: parent, previouslyCompletedAt: issued), on: repository)
        #expect(await repository.task(parent)?.isCompleted == false)
        #expect(await repository.task(boxes)?.isCompleted == true)
    }

    @Test("A Watch completion with complete_subtasks \"keep\" completes only the task; a refusal touches nothing")
    func watchKeepAndRefusal() async throws {
        let keeping = makeTreeRepository(keepsOpenSubtasks: true)
        try await CompletionCascade.perform(.complete(id: "watch-1", taskID: parent, completedAt: now), on: keeping)
        #expect(await keeping.task(parent)?.isCompleted == true)
        #expect(await keeping.task(boxes)?.isCompleted == false)

        let repository = makeTreeRepository()
        await #expect(throws: CommandError.self) {
            try await CompletionCascade.perform(
                .complete(id: "watch-2", taskID: "unknown", completedAt: now), on: repository)
        }
        let deleted = try #require(await repository.task(parent) as TaskItem?)
        try await repository.perform(.delete(deleted))
        await #expect(throws: CommandError.self) {
            try await CompletionCascade.perform(
                .complete(id: "watch-3", taskID: parent, completedAt: now), on: repository)
        }
        #expect(await repository.task(boxes)?.isCompleted == false, "The subtask is left alone")
    }
}
