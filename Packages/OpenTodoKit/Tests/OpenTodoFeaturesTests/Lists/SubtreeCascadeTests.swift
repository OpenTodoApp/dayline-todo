import Foundation
import Synchronization
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let home = P.home.en
private let work = P.work.en
private let parent = T.longTitle.en
private let boxes = T.labelBoxes.en
private let now = Fixtures.referenceDate
private let earlier = Fixtures.referenceDate.addingTimeInterval(-86_400)

/// The sample's `longTitle` (Home, due today) with a deeper tree: `labelBoxes` (open) with
/// "tape" below it; "done", completed a day earlier; "someday", parked in Someday;
/// "series", a repeating subtask; "gone", a deleted subtask; and "elsewhere", whose parent
/// is `longTitle` but which is in Work: what is done to the tree never touches it.
private func treeData() -> FixtureDataset {
    var data = Fixtures.sample(.english)
    func child(_ id: TaskID, parent: TaskID = parent, project: ProjectID? = home, position: Double) -> TaskItem {
        TaskItem(id: id, title: id.rawValue, projectID: project, parentID: parent, createdAt: now, position: position)
    }
    var done = child("done", position: 1)
    done.completedAt = earlier
    var someday = child("someday", position: 9_000)
    someday.start = .someday
    var series = child("series", position: 9_500)
    series.due = .allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
    series.serverFacts.recurrence = "every day"
    var gone = child("gone", position: 9_600)
    gone.deletedAt = earlier
    data.tasks += [
        child("tape", parent: boxes, position: 1), done, someday, series, gone,
        child("elsewhere", project: work, position: 2),
    ]
    return data
}

private func makeTreeRepository(keepsOpenSubtasks: Bool = false) -> FixtureRepository {
    let data = treeData()
    return FixtureRepository(
        projects: data.projects, tasks: data.tasks, calendar: Fixtures.referenceCalendar, now: { now },
        keepsOpenSubtasks: keepsOpenSubtasks)
}

/// The completion time of each task, `"-"` for open, `"deleted"` for a tombstone.
private func states(_ ids: [TaskID], in repository: FixtureRepository) async -> [String] {
    var result: [String] = []
    for id in ids {
        let task = await repository.task(id)
        let state =
            if task?.isDeleted == true { "deleted" } else if let at = task?.completedAt {
                at == now ? "now" : at == earlier ? "earlier" : "\(at)"
            } else { "-" }
        result.append("\(id.rawValue): \(state)")
    }
    return result
}

private let tree: [TaskID] = [parent, boxes, "tape", "done", "someday", "series", "elsewhere"]

/// Writes fail for the tasks in `failing`, once each; everything else goes to `base`.
private final class FailingRepository: Repository {
    let base: FixtureRepository
    private let failing: Mutex<Set<TaskID>>

    init(_ base: FixtureRepository, failingOnce: Set<TaskID>) {
        self.base = base
        self.failing = Mutex(failingOnce)
    }

    func perform(_ command: Command) async throws -> CommandID {
        if failing.withLock({ $0.remove(command.taskID) != nil }) { throw AppError.timeout() }
        return try await base.perform(command)
    }

    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}

/// A clock that tests move forward, so a retried write can show which time it carries.
private final class MovingClock: Sendable {
    private let date = Mutex(Fixtures.referenceDate)
    var now: Date { date.withLock { $0 } }
    func advance(by seconds: TimeInterval) { date.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// The steps ``UndoCoordinator/onPerform`` reported, in order.
@MainActor
private final class Performed {
    var steps: [UndoToast] = []
}

/// Lists on `failing`, with a clock that `clock` moves, recording every stored step.
@MainActor
private func failingLists(_ failing: FailingRepository, clock: MovingClock) -> (TaskLists, Performed) {
    let lists = TaskLists(
        repository: failing, toastDuration: .seconds(60), now: { clock.now }, calendar: Fixtures.referenceCalendar)
    let performed = Performed()
    lists.undo.onPerform = { performed.steps.append($0) }
    return (lists, performed)
}

/// Completing and deleting a parent cascade to its subtree, as per-task commands in one
/// undo step (issue #136; upstream openspec/specs/subtasks/spec.md v1.15.0, "Completing a
/// parent" and "Deleting a parent").
@Suite("Completing and deleting a task with its subtree")
@MainActor
struct SubtreeCascadeTests {
    // MARK: Completing

    @Test("Completing a parent completes every open subtask at any depth, with one time, in one step")
    func completeCascades() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))

        #expect(await lists.toggleCompletionFromRow(task))
        #expect(
            await states(tree, in: repository) == [
                "\(parent): now", "\(boxes): now", "tape: now", "done: earlier", "someday: now",
                "series: -", "elsewhere: -",
            ], "Already completed, repeating and orphaned tasks are left alone")
        #expect(lists.undo.toast?.action == .completed(title: task.title))
        #expect(lists.undo.completionFeedbackCount == 1, "One haptic for the step")
        #expect(lists.undo.failure == nil)

        // Undo reopens exactly what the completion wrote.
        await lists.undo.undo()
        #expect(
            await states(tree, in: repository) == [
                "\(parent): -", "\(boxes): -", "tape: -", "done: earlier", "someday: -", "series: -",
                "elsewhere: -",
            ])
    }

    @Test("Commands: the parent first, then the open subtree in order, all at the parent's time")
    func completionCommands() {
        let open = TaskItem(id: "a", title: "a", createdAt: now, position: 1)
        var closed = open
        closed.id = "b"
        closed.completedAt = earlier
        var deleted = open
        deleted.id = "c"
        deleted.deletedAt = earlier
        let root = TaskItem(id: "root", title: "root", createdAt: now, position: 1)
        let commands = SubtreeCompletion.commands(
            completing: root, at: now, subtree: [open, closed, deleted], keepsOpenSubtasks: false)
        #expect(commands.map(\.taskID) == ["root", "a"])
        #expect(commands.allSatisfy { if case let .complete(_, _, at, _) = $0 { at == now } else { false } })
        #expect(
            SubtreeCompletion.commands(completing: root, at: now, subtree: [open], keepsOpenSubtasks: true)
                .map(\.taskID) == ["root"])
    }

    @Test("With complete_subtasks \"keep\" only the parent is completed, and only it shows its open subtasks")
    func keepOpenSubtasks() async throws {
        let repository = makeTreeRepository(keepsOpenSubtasks: true)
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))
        let homeList = lists.projectModel(home)
        let homeRun = Task { await homeList.run() }
        defer { homeRun.cancel() }
        #expect(await eventually { homeList.tasks.contains { $0.id == boxes } })

        #expect(await lists.toggleCompletionFromRow(task))
        #expect(
            await states(tree, in: repository) == [
                "\(parent): now", "\(boxes): -", "tape: -", "done: earlier", "someday: -", "series: -",
                "elsewhere: -",
            ])
        // Still open, but in no list until the parent is open again (issue #136): the parent's
        // detail has them.
        #expect(
            await eventually {
                let ids = Set(homeList.tasks.map(\.id))
                return ids.isDisjoint(with: [parent, boxes, "tape", "series"]) && !ids.isEmpty
            })
        let detail = lists.detailModel(parent)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.subtasks.map(\.id).contains(boxes) })

        // The setting follows sync: back to completing them.
        await repository.setKeepsOpenSubtasks(false)
        await lists.undo.undo()
        #expect(await eventually { homeList.tasks.contains { $0.id == boxes } }, "Reopened: back in the list")
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(parent))))
        #expect(await repository.task(boxes)?.completedAt == now)
    }

    @Test("Reopening a parent reopens only the parent")
    func reopenOnlyParent() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(parent))))
        #expect(await lists.toggleCompletionFromRow(try #require(await repository.task(parent))))
        #expect(
            await states(tree, in: repository) == [
                "\(parent): -", "\(boxes): now", "tape: now", "done: earlier", "someday: now", "series: -",
                "elsewhere: -",
            ])
        #expect(lists.undo.toast?.action == .reopened(title: try #require(await repository.task(parent)).title))
    }

    @Test("A repeating parent moves on and leaves its subtree alone; undo puts it back")
    func repeatingParent() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let series = try #require(await repository.task("series"))
        let today = try #require(series.due?.date)
        await repository.setOccurrenceDates([today.adding(days: 1)], of: "series")
        var child = TaskItem(
            id: "series-child", title: "Child", projectID: home, parentID: "series", createdAt: now, position: 1)
        child.priority = 2
        try await repository.perform(.create(id: "add-child", task: child))

        // Issue #221: upstream rolls a repeating parent forward and leaves its subtasks.
        #expect(await lists.toggleCompletionFromRow(series))
        #expect(await repository.task("series-child")?.isCompleted == false)
        #expect(await repository.task("series")?.isCompleted == false)
        #expect(await repository.task("series")?.due == .allDay(today.adding(days: 1)))
        #expect(await repository.task(TaskID("series:\(today)"))?.completedAt == now)
        let toast = try #require(lists.undo.toast)
        // The toast names the occurrence and the next one (issue #410).
        #expect(
            toast.action
                == .completedOccurrence(RepeatCompletion(title: "series", date: today, next: today.adding(days: 1))))

        await lists.undo.undo()
        #expect(await repository.task("series")?.due == .allDay(today))
        #expect(await repository.task(TaskID("series:\(today)"))?.isDeleted == true)
    }

    @Test("When the parent's completion is not stored, no subtask is completed")
    func parentFails() async throws {
        let base = makeTreeRepository()
        let failing = FailingRepository(base, failingOnce: [parent])
        let lists = TaskLists(
            repository: failing, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
        let task = try #require(await base.task(parent))
        #expect(await lists.toggleCompletionFromRow(task) == false)
        #expect(await states([parent, boxes, "tape"], in: base) == ["\(parent): -", "\(boxes): -", "tape: -"])
        #expect(lists.undo.toast == nil)
        #expect(lists.undo.failure?.canRetry == true)
    }

    @Test("The detail's checkmark and its checklist cascade too")
    func detailCompletion() async throws {
        await rushIsOver()
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let detail = lists.detailModel(parent)
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded && detail.subtasks.contains { $0.id == boxes } })

        // A subtask with its own subtask, from the checklist.
        await detail.toggleSubtask(try #require(detail.subtasks.first { $0.id == boxes }))
        #expect(await states([boxes, "tape"], in: repository) == ["\(boxes): now", "tape: now"])
        await lists.undo.undo()
        #expect(await states([boxes, "tape"], in: repository) == ["\(boxes): -", "tape: -"])

        await detail.toggleCompletion()
        #expect(detail.task?.isCompleted == true)
        #expect(
            await states(tree, in: repository) == [
                "\(parent): now", "\(boxes): now", "tape: now", "done: earlier", "someday: now", "series: -",
                "elsewhere: -",
            ])
        #expect(await eventually { detail.subtasks.filter { !$0.isCompleted }.map(\.id) == ["series"] })
    }

    // MARK: Deleting

    @Test("Deleting a parent deletes its whole subtree in one step; undo restores exactly those tasks")
    func deleteCascades() async throws {
        let repository = makeTreeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        let task = try #require(await repository.task(parent))
        let commands = SubtreeDelete.commands(
            deleting: task, subtree: try await repository.subtree(of: parent), at: now)
        #expect(commands.map(\.taskID) == [parent, "done", boxes, "tape", "someday", "series"])

        #expect(await lists.delete(task))
        #expect(
            await states(tree + ["gone"], in: repository) == [
                "\(parent): deleted", "\(boxes): deleted", "tape: deleted", "done: deleted", "someday: deleted",
                "series: deleted", "elsewhere: -", "gone: deleted",
            ])
        #expect(await repository.task("gone")?.deletedAt == earlier, "Deleted before: untouched")
        let toast = try #require(lists.undo.toast)
        #expect(toast.action == .deleted(title: task.title))

        let inverse = try #require(await lists.undo.revert(toast.id, action: toast.action))
        #expect(
            await states(tree + ["gone"], in: repository) == [
                "\(parent): -", "\(boxes): -", "tape: -", "done: earlier", "someday: -", "series: -",
                "elsewhere: -", "gone: deleted",
            ], "Only what this deletion wrote comes back")
        #expect(await lists.undo.revert(inverse, action: toast.action, isRedo: true) != nil)
        #expect(await repository.task("tape")?.isDeleted == true)
    }

    @Test("When the parent's deletion is not stored, nothing else is deleted")
    func deleteParentFails() async throws {
        let base = makeTreeRepository()
        let failing = FailingRepository(base, failingOnce: [parent])
        let lists = TaskLists(
            repository: failing, toastDuration: .seconds(60), now: { now }, calendar: Fixtures.referenceCalendar)
        let task = try #require(await base.task(parent))
        #expect(await lists.delete(task) == false)
        #expect(await base.task(boxes)?.isDeleted == false)
        #expect(await base.pendingCommands().isEmpty)
    }

    @Test("An occurrence record is not deleted: as the parent only its refused command, as a subtask it is skipped")
    func occurrenceRecords() async throws {
        var record = TaskItem(
            id: "record", title: "record", projectID: home, parentID: parent, createdAt: now, position: 1)
        record.serverFacts.seriesID = "series"
        let root = try #require(treeData().tasks.first { $0.id == parent })
        #expect(SubtreeDelete.commands(deleting: root, subtree: [record], at: now).map(\.taskID) == [parent])
        var recordRoot = record
        recordRoot.parentID = nil
        #expect(SubtreeDelete.commands(deleting: recordRoot, subtree: [root], at: now).map(\.taskID) == ["record"])
    }

    // MARK: Retry in a grouped step (issue #136)

    @Test("Retry after the parent's completion failed completes the whole subtree at the original time, in one step")
    func retryParentCompletion() async throws {
        let base = makeTreeRepository()
        let clock = MovingClock()
        let (lists, performed) = failingLists(FailingRepository(base, failingOnce: [parent]), clock: clock)
        let task = try #require(await base.task(parent))

        #expect(await lists.toggleCompletionFromRow(task) == false)
        #expect(await base.pendingCommands().isEmpty, "Nothing was stored")
        let failure = try #require(lists.undo.failure)
        #expect(failure.canRetry)
        guard case let .performAll(commands, action, dependsOnFirst) = failure.operation else {
            Issue.record("The whole step is kept for Retry")
            return
        }
        #expect(commands.map(\.taskID) == [parent, boxes, "tape", "someday"])
        #expect(action == .completed(title: task.title))
        #expect(dependsOnFirst)

        clock.advance(by: 3_600)
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(
            await states(tree, in: base) == [
                "\(parent): now", "\(boxes): now", "tape: now", "done: earlier", "someday: now", "series: -",
                "elsewhere: -",
            ], "The subtree too, with the time of the original action")
        #expect(performed.steps.count == 1)
        #expect(lists.undo.toast?.action == .completed(title: task.title))

        await lists.undo.undo()
        #expect(
            await states(tree, in: base) == [
                "\(parent): -", "\(boxes): -", "tape: -", "done: earlier", "someday: -", "series: -",
                "elsewhere: -",
            ], "One Undo reopens all of it")
    }

    @Test("Retry after the parent's deletion failed deletes the whole subtree with one deleted_at")
    func retryParentDeletion() async throws {
        let base = makeTreeRepository()
        let clock = MovingClock()
        let (lists, performed) = failingLists(FailingRepository(base, failingOnce: [parent]), clock: clock)
        let task = try #require(await base.task(parent))

        #expect(await lists.delete(task) == false)
        #expect(await base.pendingCommands().isEmpty)
        guard case let .performAll(commands, _, true) = lists.undo.failure?.operation else {
            Issue.record("The whole step is kept for Retry")
            return
        }
        #expect(commands.map(\.taskID) == [parent, "done", boxes, "tape", "someday", "series"])

        clock.advance(by: 3_600)
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        for id in [parent, "done", boxes, "tape", "someday", "series"] {
            #expect(await base.task(id)?.deletedAt == now, "\(id): the deletion's one time, for the Trash")
        }
        #expect(await base.task("gone")?.deletedAt == earlier)
        #expect(await base.task("elsewhere")?.isDeleted == false)
        #expect(performed.steps.map(\.action) == [.deleted(title: task.title)])

        await lists.undo.undo()
        #expect(
            await states(tree + ["gone"], in: base) == [
                "\(parent): -", "\(boxes): -", "tape: -", "done: earlier", "someday: -", "series: -",
                "elsewhere: -", "gone: deleted",
            ])
    }

    @Test("Subtasks whose completion failed are retried together, as a step of their own")
    func retryFailedSubtasks() async throws {
        let base = makeTreeRepository()
        let clock = MovingClock()
        let (lists, performed) = failingLists(FailingRepository(base, failingOnce: [boxes, "tape"]), clock: clock)
        let task = try #require(await base.task(parent))

        #expect(await lists.toggleCompletionFromRow(task) == false)
        #expect(
            await states([parent, boxes, "tape", "someday"], in: base) == [
                "\(parent): now", "\(boxes): -", "tape: -", "someday: now",
            ])
        let original = try #require(performed.steps.first)
        guard case let .performAll(commands, _, dependsOnFirst) = lists.undo.failure?.operation else {
            Issue.record("Both failed subtasks are kept for Retry, not only the first")
            return
        }
        #expect(commands.map(\.taskID) == [boxes, "tape"])
        #expect(dependsOnFirst == false, "The parent is stored; the subtasks don't depend on each other")

        clock.advance(by: 3_600)
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(
            await states([parent, boxes, "tape", "someday"], in: base) == [
                "\(parent): now", "\(boxes): now", "tape: now", "someday: now",
            ], "At the parent's time")
        #expect(performed.steps.count == 2, "Retry is a step of its own")
        let retried = performed.steps[1]
        #expect(retried.id != original.id)
        #expect(retried.action == original.action)

        // Each step's Undo reverts exactly the writes it made.
        #expect(await lists.undo.revert(retried.id, action: retried.action) != nil)
        #expect(
            await states([parent, boxes, "tape", "someday"], in: base) == [
                "\(parent): now", "\(boxes): -", "tape: -", "someday: now",
            ])
        #expect(await lists.undo.revert(original.id, action: original.action) != nil)
        #expect(
            await states([parent, boxes, "tape", "someday"], in: base) == [
                "\(parent): -", "\(boxes): -", "tape: -", "someday: -",
            ])
    }

    @Test("Retry after the original step was undone stores only the retried write")
    func retryAfterUndo() async throws {
        let base = makeTreeRepository()
        let (lists, performed) = failingLists(FailingRepository(base, failingOnce: ["tape"]), clock: MovingClock())
        let task = try #require(await base.task(parent))
        #expect(await lists.toggleCompletionFromRow(task) == false)
        let original = try #require(performed.steps.first)
        #expect(await lists.undo.revert(original.id, action: original.action) != nil)
        #expect(lists.undo.failure != nil, "Undo leaves the failure for Retry")

        await lists.undo.retry()
        #expect(
            await states([parent, boxes, "tape", "someday"], in: base) == [
                "\(parent): -", "\(boxes): -", "tape: now", "someday: -",
            ], "What the user retried, nothing the Undo reverted")
        let retried = try #require(performed.steps.last)
        #expect(await lists.undo.revert(retried.id, action: retried.action) != nil)
        #expect(await states(["tape"], in: base) == ["tape: -"])
    }

    // MARK: The single-task read

    @Test("A subtask parked in Someday without a project opens in the detail")
    func parkedSubtaskOpens() async throws {
        await rushIsOver()
        let repository = makeRepository()
        let (lists, run) = makeLists(repository)
        defer { run.cancel() }
        try await repository.perform(
            .create(id: "add-parent", task: TaskItem(id: "np", title: "No project", createdAt: now, position: 1)))
        var parked = TaskItem(id: "sp", title: "Parked subtask", parentID: "np", createdAt: now, position: 1)
        parked.start = .someday
        try await repository.perform(.create(id: "add-parked", task: parked))

        let detail = lists.detailModel("sp")
        let detailRun = Task { await detail.run() }
        defer { detailRun.cancel() }
        #expect(await eventually { detail.phase == .loaded })
        #expect(detail.task?.title == "Parked subtask")
    }
}
