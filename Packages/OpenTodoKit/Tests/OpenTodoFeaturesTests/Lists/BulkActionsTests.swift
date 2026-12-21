import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let home = P.home.en
private let work = P.work.en
private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)

/// A small tree in Home: "parent" (due today) with "child", which has "grandchild"; and
/// "sibling", a subtask of "parent" that is not selected in most tests. Next to it: "a" and
/// "b" (Inbox, open), "done" (completed), "series" (repeating, due today, Home), "series2"
/// (repeating, due today, Inbox) and "record" (an occurrence record of "series", completed).
private func bulkData() -> FixtureDataset {
    var data = Fixtures.sample(.english)
    func task(
        _ id: TaskID, parent: TaskID? = nil, project: ProjectID? = home, position: Double, due: Due? = nil
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, projectID: project, parentID: parent, createdAt: now,
            position: position)
    }
    var done = task("done", project: nil, position: 7)
    done.completedAt = now.addingTimeInterval(-3_600)
    var series = task("series", position: 8, due: .allDay(today))
    series.serverFacts.recurrence = "every day"
    var series2 = task("series2", project: nil, position: 9, due: .allDay(today))
    series2.serverFacts.recurrence = "every week"
    var record = task("record", position: 10, due: .allDay(today.adding(days: -1)))
    record.completedAt = now.addingTimeInterval(-86_400)
    record.serverFacts.seriesID = "series"
    record.serverFacts.occurrenceDate = today.adding(days: -1)
    data.tasks += [
        task("parent", position: 1, due: .allDay(today)),
        task("child", parent: "parent", position: 2),
        task("grandchild", parent: "child", position: 3),
        task("sibling", parent: "parent", position: 4),
        task("a", project: nil, position: 5),
        task("b", project: nil, position: 6),
        done, series, series2, record,
    ]
    return data
}

private func makeBulkRepository(keepsOpenSubtasks: Bool = false) -> FixtureRepository {
    let data = bulkData()
    let repository = FixtureRepository(
        projects: data.projects, tasks: data.tasks, calendar: calendar, now: { now },
        keepsOpenSubtasks: keepsOpenSubtasks)
    return repository
}

@MainActor
private func makeBulkLists(_ repository: FixtureRepository) -> TaskLists {
    TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
}

/// The stored tasks with `ids`, as they are now.
private func tasks(_ ids: [TaskID], in repository: FixtureRepository) async throws -> [TaskItem] {
    var result: [TaskItem] = []
    for id in ids { result.append(try #require(await repository.task(id))) }
    return result
}

/// The completion time of each task, `"-"` for open, `"deleted"` for a tombstone.
private func states(_ ids: [TaskID], in repository: FixtureRepository) async -> [String] {
    var result: [String] = []
    for id in ids {
        let task = await repository.task(id)
        let state =
            if task?.isDeleted == true { "deleted" } else if let at = task?.completedAt {
                at == now ? "now" : "earlier"
            } else { "-" }
        result.append("\(id.rawValue): \(state)")
    }
    return result
}

private func item(_ id: TaskID, parent: TaskID? = nil, project: ProjectID? = nil, completed: Bool = false) -> TaskItem {
    var task = TaskItem(id: id, title: id.rawValue, projectID: project, parentID: parent, createdAt: now, position: 1)
    if completed { task.completedAt = now }
    return task
}

@Suite("Mac menu commands and what covers the list")
struct MenuTasksTests {
    @Test("Under Quick Add or a sheet the menu bar has no tasks to act on")
    func covered() {
        let rows = [item("a"), item("b")]
        for ids: Set<TaskID> in [["a"], ["a", "b"]] {
            let selection = BulkSelection(ids, in: rows)
            #expect(selection.menuTasks(in: .none, isCovered: false)?.map(\.id) == ids.sorted { $0.rawValue < $1.rawValue })
            #expect(selection.menuTasks(in: .none, isCovered: true) == nil)
        }
    }

    @Test("Nor without a selection, or with a task the user may only view")
    func readOnly() {
        let team = Team(me: "me", memberships: [ProjectMembership(projectID: home, role: .viewer)])
        let rows = [item("mine"), item("viewed", project: home)]
        #expect(BulkSelection([], in: rows).menuTasks(in: team, isCovered: false) == nil)
        #expect(BulkSelection(["mine"], in: rows).menuTasks(in: team, isCovered: false)?.map(\.id) == ["mine"])
        #expect(BulkSelection(["viewed"], in: rows).menuTasks(in: team, isCovered: false) == nil)
        #expect(BulkSelection(["mine", "viewed"], in: rows).menuTasks(in: team, isCovered: false) == nil)
    }
}

@MainActor
@Suite("Phone task selection")
struct PhoneTaskSelectionTests {
    @Test("Taps toggle visible rows, and refreshed rows prune stale selections")
    func selectionTracksVisibleRows() {
        let selection = PhoneTaskSelection()
        let first = item("first")
        let second = item("second")
        selection.updateRows([first, second, first])
        selection.toggle(first.id)
        #expect(selection.selection.count == 0)
        selection.begin()
        selection.toggle(second.id)
        selection.toggle(first.id)
        selection.toggle("hidden")
        #expect(selection.selection.tasks.map(\.id) == [first.id, second.id])
        selection.toggle(first.id)
        #expect(selection.selection.tasks == [second])
        selection.updateRows([first])
        selection.updateRows([first, second])
        #expect(selection.selection.count == 0)
        selection.toggle(first.id)
        selection.end()
        selection.begin()
        #expect(selection.selection.count == 0)
    }

    @Test("Select from the list's menu starts with nothing selected and no actions")
    func beginsEmpty() {
        let selection = PhoneTaskSelection()
        #expect(!selection.canBegin, "A list without tasks has nothing to select")
        let first = item("first")
        selection.updateRows([first])
        #expect(selection.canBegin)
        selection.begin()
        #expect(selection.isActive && !selection.canBegin)
        #expect(selection.selection.count == 0)
        #expect(selection.commands(in: .none).isEmpty)
        #expect(selection.start(.complete, in: .none) == nil)
        #expect(!selection.isApplying)
        selection.toggle(first.id)
        #expect(selection.commands(in: .none) == [.complete, .when, .move, .delete])
        selection.end()
        #expect(selection.canBegin)
    }

    @Test("A viewer in a mixed selection disables actions on the entire selection")
    func viewerDisablesActions() {
        let selection = PhoneTaskSelection()
        let personal = item("personal")
        let shared = item("shared", project: home)
        let team = Team(me: "me", memberships: [ProjectMembership(projectID: home, role: .viewer)])
        selection.updateRows([personal, shared])
        selection.begin()
        selection.toggle(personal.id)
        selection.toggle(shared.id)
        #expect(selection.commands(in: team).isEmpty)
        #expect(selection.start(.complete, in: team) == nil)
        selection.toggle(shared.id)
        #expect(selection.commands(in: team) == [.complete, .when, .move, .delete])
    }

    @Test("Completed tasks cannot be completed or scheduled from Select mode")
    func completedTasks() {
        let selection = PhoneTaskSelection()
        let done = item("done", completed: true)
        selection.updateRows([done])
        selection.begin()
        selection.toggle(done.id)
        #expect(selection.commands(in: .none) == [.move, .delete])
    }

    @Test("Completing three selected tasks creates one Undo step")
    func completeAndUndo() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let selection = PhoneTaskSelection()
        let ids: [TaskID] = ["a", "b", "parent"]
        selection.updateRows(try await tasks(ids, in: repository))
        selection.begin()
        for id in ids { selection.toggle(id) }
        let batch = try #require(selection.start(.complete, in: .none))
        #expect(selection.start(.delete, in: .none) == nil)
        #expect(await lists.completeAll(batch.tasks).changed == 3)
        selection.finish()
        #expect(!selection.isActive)
        #expect(await states(ids, in: repository) == ["a: now", "b: now", "parent: now"])
        await lists.undo.undo()
        #expect(await states(ids, in: repository) == ["a: -", "b: -", "parent: -"])
    }
}

/// The Mac's multi-selection (issue #194): which commands a selection offers, how a bulk
/// action turns it into commands without writing a subtask twice, and that each bulk
/// action is one undo step with one Retry.
@Suite("Bulk actions on a multi-selection")
struct BulkSelectionTests {
    @Test("A single selected ID takes the first visible occurrence or none if it disappeared")
    func firstVisibleOccurrence() {
        let first = item("a")
        let rows = [item("b"), first, item("a", completed: true)]
        #expect(BulkSelection(["a"], in: rows).tasks == [first])
        #expect(BulkSelection(["missing"], in: rows).tasks.isEmpty)
    }

    @Test("The selection is the selected rows in display order, each once; hidden IDs don't count")
    func selectionOrder() {
        let rows = [item("a"), item("b"), item("c"), item("a")]
        let selection = BulkSelection(["c", "a", "gone"], in: rows)
        #expect(selection.tasks.map(\.id) == ["a", "c"])
        #expect(selection.isMultiple)
        #expect(!BulkSelection(["b", "gone"], in: rows).isMultiple)
        #expect(BulkSelection([], in: rows).commands.isEmpty)
    }

    @Test("Open tasks offer Complete and When; only completed ones offer Mark as Not Done")
    func commands() {
        let open = BulkSelection(["a", "b"], in: [item("a"), item("b", completed: true)])
        #expect(open.commands == [.complete, .when, .move, .priority, .delete])
        #expect(open.openTasks.map(\.id) == ["a"])
        #expect(!open.isAllCompleted)

        let done = BulkSelection(["a", "b"], in: [item("a", completed: true), item("b", completed: true)])
        #expect(done.isAllCompleted)
        #expect(done.commands == [.reopen, .move, .priority, .delete])
    }

    @Test("Delete is offered while one selected task can be deleted")
    func deleteNeedsOneDeletable() {
        var record = item("record", completed: true)
        record.serverFacts.seriesID = "series"
        var other = record
        other.id = "other"
        #expect(!BulkSelection(["record", "other"], in: [record, other]).commands.contains(.delete))
        #expect(BulkSelection(["record", "a"], in: [record, item("a")]).commands.contains(.delete))
    }

    @Test("The shared project and priority check the menus; mixed values check nothing")
    func sharedValues() {
        var high = item("a", project: work)
        high.priority = 1
        let mixed = BulkSelection(["a", "b"], in: [high, item("b")])
        #expect(mixed.sharedProject == nil)
        #expect(mixed.sharedPriority == nil)

        let inbox = BulkSelection(["b", "c"], in: [item("b"), item("c")])
        #expect(inbox.sharedProject == SharedValue<ProjectID?>(nil), "No project is a shared value")
        #expect(inbox.sharedPriority == TaskItem.defaultPriority)
        #expect(BulkSelection(["a"], in: [high]).sharedProject == SharedValue<ProjectID?>(work))
    }

    @Test("A selected task inside another selected task's subtree is covered, at any depth")
    func covered() {
        let parent = item("parent")
        let child = item("child", parent: "parent")
        let grandchild = item("grandchild", parent: "child")
        let subtrees: [TaskID: [TaskItem]] = ["parent": [child, grandchild], "child": [grandchild]]
        #expect(BulkPlan.covered([grandchild, parent], subtrees: subtrees) == ["grandchild"])
        #expect(BulkPlan.covered([parent, child, grandchild], subtrees: subtrees) == ["child", "grandchild"])
        #expect(BulkPlan.covered([child, item("other")], subtrees: subtrees).isEmpty)
    }

    @Test("Units never write a task twice; a unit whose own task is written already is dropped")
    func unitsDeduplicate() {
        let a = item("a")
        let b = item("b", parent: "a")
        let c = item("c", parent: "b")
        let d = item("d")
        func complete(_ ids: [TaskID]) -> [Command] {
            ids.map { Command.complete(item($0), at: now) }
        }
        let cascades: [TaskID: [TaskID]] = ["a": ["a", "b", "c"], "b": ["b", "c"], "c": ["c"], "d": ["d"]]
        let units = BulkPlan.units(for: [a, b, d, a]) { complete(cascades[$0.id] ?? []) }
        #expect(units.map(\.task.id) == ["a", "d"])
        #expect(units.map { $0.commands.map(\.taskID) } == [["a", "b", "c"], ["d"]])

        // Child first: the parent's unit leaves out what the child's already writes.
        let childFirst = BulkPlan.units(for: [b, a]) { complete(cascades[$0.id] ?? []) }
        #expect(childFirst.map { $0.commands.map(\.taskID) } == [["b", "c"], ["a"]])

        let skipped = BulkPlan.units(for: [a, c, d], skipping: ["c"]) { complete([$0.id]) }
        #expect(skipped.map(\.task.id) == ["a", "d"])
        #expect(BulkPlan.units(for: [a]) { _ in [] }.isEmpty, "Nothing to change: no unit")
    }

    @Test("After the selection leaves the list, the row below the last selected one is selected")
    func neighbourOfAll() {
        let rows: [TaskID] = ["a", "b", "c", "d", "e"]
        #expect(TaskSelection.neighbour(ofAll: ["b", "d"], in: rows) == "e")
        #expect(TaskSelection.neighbour(ofAll: ["d", "e"], in: rows) == "c")
        #expect(TaskSelection.neighbour(ofAll: ["a", "c", "e"], in: rows) == "d")
        #expect(TaskSelection.neighbour(ofAll: Set(rows), in: rows) == nil)
        #expect(TaskSelection.neighbour(ofAll: ["x"], in: rows) == nil)
        #expect(TaskSelection.neighbour(ofAll: ["b"], in: rows) == TaskSelection.neighbour(of: "b", in: rows))
    }
}

@Suite("Bulk actions against a repository")
@MainActor
struct BulkActionTests {
    @Test("Complete: every task with its subtree, a selected subtask once, one undo and one redo step")
    func completeAll() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        var performed: [UndoToast] = []
        var reversedActions: [UndoAction] = []
        var redoFlags: [Bool] = []
        lists.undo.onPerform = { performed.append($0) }
        lists.undo.onRevert = { action, isRedo in
            reversedActions.append(action)
            redoFlags.append(isRedo)
        }
        let ids: [TaskID] = ["parent", "child", "grandchild", "sibling", "a", "b", "done"]
        let selection = try await tasks(["a", "grandchild", "parent", "b", "done"], in: repository)

        let outcome = await lists.completeAll(selection)
        #expect(outcome == BulkOutcome(changed: 3, unchanged: 2))
        #expect(
            await states(ids, in: repository) == [
                "parent: now", "child: now", "grandchild: now", "sibling: now", "a: now", "b: now", "done: earlier",
            ])
        #expect(performed.count == 1)
        let step = try #require(performed.first)
        #expect(step.action == .completedTasks(count: 3))
        #expect(UndoActionText(step.action).key == "Completed %lld tasks")

        let redo = try #require(await lists.undo.revert(step.id, action: step.action))
        #expect(reversedActions == [step.action])
        #expect(redoFlags == [false])
        #expect(
            await states(ids, in: repository) == [
                "parent: -", "child: -", "grandchild: -", "sibling: -", "a: -", "b: -", "done: earlier",
            ])
        #expect(await lists.undo.revert(redo, action: step.action, isRedo: true) != nil)
        #expect(reversedActions == [step.action, step.action])
        #expect(redoFlags == [false, true])
        #expect(performed == [step], "Reversals have their own feedback and must not register as fresh writes")
        #expect(await states(["parent", "grandchild", "a", "b"], in: repository).allSatisfy { $0.hasSuffix("now") })
    }

    @Test("Complete while the account keeps open subtasks: a selected subtask is still completed")
    func completeAllKeepingSubtasks() async throws {
        let repository = makeBulkRepository(keepsOpenSubtasks: true)
        let lists = makeBulkLists(repository)
        let selection = try await tasks(["parent", "grandchild"], in: repository)
        #expect(await lists.completeAll(selection) == BulkOutcome(changed: 2))
        #expect(
            await states(["parent", "child", "grandchild", "sibling"], in: repository) == [
                "parent: now", "child: -", "grandchild: now", "sibling: -",
            ])
    }

    @Test("A parent and its subtask selected complete as the parent, once each")
    func completeParentAndChild() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let selection = try await tasks(["child", "parent"], in: repository)
        // The child comes first in the selection; the parent's cascade completes it.
        #expect(await lists.completeAll(selection) == BulkOutcome(changed: 1, unchanged: 1))
        #expect(lists.undo.toast?.action == .completed(title: "parent"))
        #expect(
            await states(["parent", "child", "grandchild", "sibling"], in: repository).allSatisfy {
                $0.hasSuffix("now")
            })
    }

    @Test("Offline, repeating tasks fail and everything else is completed; one Retry completes them")
    func completeAllWithRepeatingTasksOffline() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        await repository.setOccurrenceDates([today.adding(days: 1)], of: "series")
        await repository.setOccurrenceDates([today.adding(days: 7)], of: "series2")
        await repository.setOffline(true)
        let selection = try await tasks(["a", "series", "b", "series2"], in: repository)

        let outcome = await lists.completeAll(selection)
        #expect(outcome == BulkOutcome(changed: 2, failed: 2))
        #expect(await states(["a", "b"], in: repository) == ["a: now", "b: now"])
        #expect(await repository.task("series")?.due == .allDay(today), "Not moved on")
        #expect(lists.undo.toast?.action == .completedTasks(count: 2), "The step names what it completed")

        let failure = try #require(lists.undo.failure)
        #expect(failure.canRetry)
        #expect(failure.changeCount == 2)
        #expect(failure.reason == .needsConnection(.offline))
        #expect(failure.completesRepeatingTask(among: selection))
        #expect(!failure.completesRepeatingTask(among: try await tasks(["a", "b"], in: repository)))
        guard case let .performBatch(units, action) = failure.operation else {
            Issue.record("Both repeating tasks are kept for one Retry")
            return
        }
        #expect(units.map { $0.map(\.taskID) } == [["series"], ["series2"]])
        #expect(action == .completedTasks(count: 2))

        await repository.setOffline(false)
        var performed: [UndoToast] = []
        lists.undo.onPerform = { performed.append($0) }
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(performed.count == 1, "Retry is one step of its own")
        #expect(await repository.task("series")?.due == .allDay(today.adding(days: 1)))
        #expect(await repository.task("series2")?.due == .allDay(today.adding(days: 7)))
        #expect(await repository.task(TaskID("series:\(today)"))?.completedAt == now)

        // Its undo reverts both occurrence actions.
        let step = try #require(performed.first)
        #expect(await lists.undo.revert(step.id, action: step.action) != nil)
        #expect(await repository.task("series")?.due == .allDay(today))
        #expect(await repository.task("series2")?.due == .allDay(today))
    }

    @Test("Online, a repeating task completes through the server in the same undo step")
    func completeAllWithRepeatingTaskOnline() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        await repository.setOccurrenceDates([today.adding(days: 1)], of: "series")
        let selection = try await tasks(["a", "series"], in: repository)
        #expect(await lists.completeAll(selection) == BulkOutcome(changed: 2))
        #expect(await repository.task("series")?.due == .allDay(today.adding(days: 1)))
        await lists.undo.undo()
        #expect(await repository.task("series")?.due == .allDay(today))
        #expect(await states(["a"], in: repository) == ["a: -"])
    }

    @Test("When the first write fails, Retry stores that task's whole cascade")
    func retryKeepsTheCascade() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let selection = try await tasks(["parent", "a"], in: repository)
        await repository.setFailure(.throwingOnce(.timeout()))

        #expect(await lists.completeAll(selection) == BulkOutcome(changed: 1, failed: 1))
        #expect(await states(["parent", "child", "a"], in: repository) == ["parent: -", "child: -", "a: now"])
        let failure = try #require(lists.undo.failure)
        #expect(failure.changeCount == 4, "The parent and its three open subtasks")
        await lists.undo.retry()
        #expect(lists.undo.failure == nil)
        #expect(
            await states(["parent", "child", "grandchild", "sibling"], in: repository).allSatisfy {
                $0.hasSuffix("now")
            })
    }

    @Test("Mark as Not Done reopens the completed tasks only, one step")
    func reopenAll() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        _ = await lists.completeAll(try await tasks(["a", "b"], in: repository))
        let selection = try await tasks(["a", "b", "done", "child"], in: repository)

        #expect(await lists.reopenAll(selection) == BulkOutcome(changed: 3, unchanged: 1))
        #expect(await states(["a", "b", "done", "child"], in: repository) == ["a: -", "b: -", "done: -", "child: -"])
        #expect(lists.undo.toast?.action == .reopenedTasks(count: 3))
        await lists.undo.undo()
        #expect(
            await states(["a", "b", "done"], in: repository) == ["a: now", "b: now", "done: earlier"])
    }

    @Test("Move: a selected subtask goes with its parent and keeps its place under it")
    func moveAll() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let run = Task { await lists.projects.run() }
        defer { run.cancel() }
        let selection = try await tasks(["grandchild", "parent", "a"], in: repository)

        #expect(await lists.moveAll(selection, toProject: work) == BulkOutcome(changed: 2, unchanged: 1))
        for id: TaskID in ["parent", "child", "grandchild", "sibling", "a"] {
            #expect(await repository.task(id)?.projectID == work, "\(id) in Work")
        }
        #expect(await repository.task("grandchild")?.parentID == "child")
        #expect(await repository.task("child")?.parentID == "parent")
        #expect(await repository.task("parent")?.parentID == nil)

        await lists.undo.undo()
        for id: TaskID in ["parent", "child", "grandchild", "sibling"] {
            #expect(await repository.task(id)?.projectID == home)
        }
        #expect(await repository.task("a")?.projectID == nil)
    }

    @Test("Move within the same project leaves a selected subtask under its parent")
    func moveAllWithinProject() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let selection = try await tasks(["parent", "child", "a"], in: repository)
        #expect(await lists.moveAll(selection, toProject: home) == BulkOutcome(changed: 1, unchanged: 2))
        #expect(await repository.task("child")?.parentID == "parent")
        #expect(await repository.task("a")?.projectID == home)
    }

    @Test("Delete: every task with its subtree, one time, one step; an occurrence record is refused")
    func deleteAll() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let selection = try await tasks(["child", "parent", "record", "b"], in: repository)

        let outcome = await lists.deleteAll(selection)
        #expect(outcome == BulkOutcome(changed: 2, unchanged: 1, failed: 1))
        #expect(
            await states(["parent", "child", "grandchild", "sibling", "b", "record"], in: repository) == [
                "parent: deleted", "child: deleted", "grandchild: deleted", "sibling: deleted", "b: deleted",
                "record: earlier",
            ])
        let deletedAt = await repository.task("grandchild")?.deletedAt
        #expect(deletedAt != nil)
        #expect(await repository.task("b")?.deletedAt == deletedAt, "One deleted_at for the whole action")
        #expect(lists.undo.toast?.action == .deletedTasks(count: 2))
        let failure = try #require(lists.undo.failure)
        #expect(failure.reason == .unsupported(.occurrenceDelete))
        #expect(!failure.canRetry)
        guard case let .perform(command, action) = failure.operation else {
            Issue.record("The refused delete is the failure")
            return
        }
        #expect(command.taskID == "record")
        #expect(action == .deleted(title: "record"))

        await lists.undo.undo()
        #expect(
            await states(["parent", "child", "grandchild", "sibling", "b"], in: repository) == [
                "parent: -", "child: -", "grandchild: -", "sibling: -", "b: -",
            ])
    }

    @Test("When: the open tasks get the choice in one step; completed ones are left alone")
    func applyWhenToAll() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        let selection = try await tasks(["a", "b", "done"], in: repository)

        let outcome = await lists.applyWhenToAll(.tomorrow, to: selection, calendar: calendar)
        #expect(outcome == BulkOutcome(changed: 2, unchanged: 1))
        #expect(await repository.task("a")?.due == .allDay(today.adding(days: 1)))
        #expect(await repository.task("b")?.due == .allDay(today.adding(days: 1)))
        #expect(await repository.task("done")?.due == nil)
        #expect(lists.undo.toast?.action == .scheduled(.tomorrow))
        await lists.undo.undo()
        #expect(await repository.task("a")?.due == nil)
        #expect(await repository.task("b")?.due == nil)
    }

    @Test("A single task of a selection keeps its own undo text")
    func singleUnitKeepsItsText() async throws {
        let repository = makeBulkRepository()
        let lists = makeBulkLists(repository)
        #expect(await lists.completeAll(try await tasks(["a", "done"], in: repository)).changed == 1)
        #expect(lists.undo.toast?.action == .completed(title: "a"))
        #expect(await lists.deleteAll(try await tasks(["b"], in: repository)).changed == 1)
        #expect(lists.undo.toast?.action == .deleted(title: "b"))
    }
}
