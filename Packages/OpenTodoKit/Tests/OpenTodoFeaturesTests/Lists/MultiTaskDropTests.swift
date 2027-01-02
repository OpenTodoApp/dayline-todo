import Foundation
import Testing
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository

private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar
private let today = CalendarDay(now, in: calendar)
private let tomorrow = today.adding(days: 1)
private let thursday = today.adding(days: 2)

/// Project "p" ("Home") with the section "s" ("Kitchen"): "a", "b", "c", "d" under No
/// section, "k1" and "k2" in Kitchen with "sub" a subtask of "k1"; project "q" ("Work") with
/// "w" and its subtask "ws"; "i1", "i2" in the Inbox; "done" completed in No section; "t1",
/// "t2", "t3" due today, "m1", "m2" tomorrow, "h1" (07:00) and "h2" on the day after.
private func dataset() -> (projects: [Project], sections: [ProjectSection], tasks: [TaskItem]) {
    func task(
        _ id: TaskID, project: ProjectID? = nil, section: SectionID? = nil, parent: TaskID? = nil, due: Due? = nil,
        at position: Double
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, due: due, projectID: project, sectionID: section, parentID: parent,
            createdAt: now, position: position)
    }
    var done = task("done", project: "p", at: 500)
    done.completedAt = now
    return (
        [Project(id: "p", name: "Home", position: 1), Project(id: "q", name: "Work", position: 2)],
        [ProjectSection(id: "s", name: "Kitchen", projectID: "p", position: 1)],
        [
            task("a", project: "p", at: 1_000), task("b", project: "p", at: 2_000),
            task("c", project: "p", at: 3_000), task("d", project: "p", at: 4_000),
            task("k1", project: "p", section: "s", at: 1_000),
            task("sub", project: "p", section: "s", parent: "k1", at: 1_500),
            task("k2", project: "p", section: "s", at: 2_000),
            task("w", project: "q", at: 1_000), task("ws", project: "q", parent: "w", at: 2_000),
            task("i1", at: 1_000), task("i2", at: 2_000), done,
            task("t1", due: .allDay(today), at: 100), task("t2", due: .allDay(today), at: 200),
            task("t3", due: .allDay(today), at: 300),
            task("m1", due: .allDay(tomorrow), at: 1_000), task("m2", due: .allDay(tomorrow), at: 2_000),
            task("h1", due: .floating(thursday, hour: 7), at: 3_000), task("h2", due: .allDay(thursday), at: 4_000),
        ]
    )
}

/// Dragging several selected tasks on the Mac: every one of them moves, as one undo step.
@Suite("Drag and drop of several tasks")
@MainActor
struct MultiTaskDropTests {
    private let repository: FixtureRepository = {
        let data = dataset()
        return FixtureRepository(
            projects: data.projects, tasks: data.tasks, sections: data.sections, calendar: calendar, now: { now })
    }()

    private func lists() async -> (TaskLists, Task<Void, Never>) {
        let lists = TaskLists(repository: repository, toastDuration: .seconds(60), now: { now }, calendar: calendar)
        let run = Task { await lists.run() }
        #expect(
            await eventually { lists.projects.hasLoaded && lists.today.hasLoaded && lists.upcoming.hasLoaded })
        return (lists, run)
    }

    private func tasks(_ ids: [TaskID]) async throws -> [TaskItem] {
        var result: [TaskItem] = []
        for id in ids { result.append(try #require(await repository.task(id))) }
        return result
    }

    /// The IDs of `ids` in `(position, id)` order.
    private func order(_ ids: [TaskID]) async throws -> [TaskID] {
        try await tasks(ids).sorted { ($0.position, $0.id.rawValue) < ($1.position, $1.id.rawValue) }.map(\.id)
    }

    private func rows(_ day: CalendarDay, in lists: TaskLists) -> [TaskItem] {
        lists.upcoming.days.first { $0.day == day }?.tasks ?? []
    }

    // MARK: - What is dragged

    @Test("A drag of a selected row takes the whole selection, of any other row only that one")
    func dragged() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = try await tasks(["a", "b", "done", "c"])
        let (a, d) = (rows[0], try #require(await repository.task("d")))
        #expect(lists.dragged(with: a, selection: ["c", "a", "done"], in: rows).map(\.id) == ["a", "c"])
        #expect(lists.dragged(with: a, selection: ["a"], in: rows).map(\.id) == ["a"])
        #expect(lists.dragged(with: a, selection: ["b", "c"], in: rows).map(\.id) == ["a"])
        #expect(lists.dragged(with: d, selection: ["a", "d"], in: rows).map(\.id) == ["d"], "Not a row of the list")
    }

    @Test("Every dragged row can name the whole selection: each task is dropped once, a completed one not at all")
    func droppedOnce() async {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let refs = (["b", "a", "done", "b", "a", "gone"] as [TaskID]).map { lists.ref($0) }
        #expect(await lists.droppedTasks(refs).map(\.id) == ["b", "a"])
    }

    // MARK: - Projects and days

    @Test("On a project: all move with their subtasks, and one Undo brings them all back")
    func ontoProject() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await lists.drop(try await tasks(["i1", "a", "w", "ws"]), onProject: "p"))
        #expect(try await tasks(["i1", "a", "w", "ws"]).allSatisfy { $0.projectID == "p" })
        #expect(await repository.task("ws")?.parentID == "w", "It went with its parent")
        #expect(lists.undo.toast?.action == .moved(projectName: "Home"))
        await lists.undo.undo()
        #expect(try await tasks(["i1", "a", "w", "ws"]).map(\.projectID) == [nil, "p", "q", "q"])
    }

    @Test("On the Inbox: all leave their projects")
    func ontoInbox() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await lists.drop(try await tasks(["a", "k2", "i1"]), onProject: nil))
        #expect(try await tasks(["a", "k2", "i1"]).allSatisfy { $0.projectID == nil && $0.sectionID == nil })
    }

    @Test("On a day: all get it and keep their times, as one step")
    func ontoDay() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        #expect(await lists.drop(try await tasks(["a", "h1", "t1"]), onDay: tomorrow))
        #expect(
            try await tasks(["a", "h1", "t1"]).map(\.due)
                == [.allDay(tomorrow), .floating(tomorrow, hour: 7), .allDay(tomorrow)])
        #expect(lists.undo.toast?.action == .scheduled(.date(tomorrow)))
        await lists.undo.undo()
        #expect(
            try await tasks(["a", "h1", "t1"]).map(\.due) == [nil, .floating(thursday, hour: 7), .allDay(today)])
    }

    // MARK: - Manual order

    @Test(
        "Among the rows of their heading they go to the place one after the other",
        arguments: [
            // Dragged, index as the list reports it, the order afterwards.
            (["a", "b"], 4, ["c", "d", "a", "b"]),
            (["c", "d"], 0, ["c", "d", "a", "b"]),
            (["a", "d"], 2, ["b", "a", "d", "c"]),
            (["a", "c"], 3, ["b", "a", "c", "d"]),
            (["b", "c"], 2, ["a", "b", "c", "d"]),
        ] as [([TaskID], Int, [TaskID])])
    func reorder(dragged: [TaskID], index: Int, expected: [TaskID]) async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let all: [TaskID] = ["a", "b", "c", "d"]
        let before = try await tasks(all)
        #expect(await lists.drop(try await tasks(dragged), at: index, in: before, heading: .section("p", nil)))
        #expect(try await order(all) == expected)
        guard expected != all else {
            #expect(try await tasks(all) == before, "Nothing is written where nothing moves")
            #expect(lists.undo.toast == nil)
            return
        }
        #expect(lists.undo.toast?.action == .reordered)
        await lists.undo.undo()
        #expect(try await tasks(all).map(\.position) == before.map(\.position))
    }

    @Test("Where no number fits between the neighbours the rows around them are renumbered once")
    func crowded() throws {
        func row(_ id: TaskID, _ position: Double) -> TaskItem {
            TaskItem(id: id, title: id.rawValue, createdAt: now, position: position)
        }
        let list = [row("a", 1), row("b", 1.000_000_000_000_000_2), row("c", 3_000), row("d", 4_000)]
        let positions = TaskOrder.placing([list[2], list[3]], at: 1, in: list, fallback: 0) { _ in true }
        #expect(positions.sorted { $0.value < $1.value }.map(\.key) == ["a", "c", "d", "b"])
        #expect(Set(positions.values).count == 4)
    }

    @Test("Into another heading: section and place, and a subtask stays under a parent that comes along")
    func intoSection() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let list = try await tasks(["a", "b", "c", "d"])
        // "c" is already there: it joins the others at the place of the drop.
        #expect(await lists.drop(try await tasks(["k1", "sub", "c"]), at: 1, in: list, heading: .section("p", nil)))
        #expect(try await order(["a", "b", "c", "d", "k1", "sub"]) == ["a", "k1", "sub", "c", "b", "d"])
        #expect(try await tasks(["k1", "sub", "c"]).allSatisfy { $0.projectID == "p" && $0.sectionID == nil })
        #expect(await repository.task("sub")?.parentID == "k1")
        #expect(lists.undo.toast?.action == .moved(projectName: "Home"))
        await lists.undo.undo()
        #expect(try await tasks(["k1", "sub"]).allSatisfy { $0.sectionID == "s" })
        #expect(try await order(["a", "b", "c", "d"]) == ["a", "b", "c", "d"])
    }

    @Test("On a heading's header: last, in the order dragged; a subtask without its parent leaves it")
    func ontoHeading() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let list = try await tasks(["a", "b", "c", "d"])
        #expect(await lists.drop(try await tasks(["sub", "k2"]), onHeading: .section("p", nil), list: list))
        #expect(try await order(["a", "b", "c", "d", "sub", "k2"]) == ["a", "b", "c", "d", "sub", "k2"])
        #expect(await repository.task("sub")?.parentID == nil)
    }

    @Test("Tasks of several projects: all arrive, those of another project with their subtasks, one Undo")
    func mixedProjects() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let list = try await tasks(["k1", "sub", "k2"])
        #expect(await lists.drop(try await tasks(["a", "w", "i1"]), at: 0, in: list, heading: .section("p", "s")))
        #expect(await repository.task("a")?.sectionID == "s")
        #expect(try await tasks(["w", "ws", "i1"]).allSatisfy { $0.projectID == "p" })
        #expect(lists.undo.toast?.action == .moved(projectName: "Home › Kitchen"))
        await lists.undo.undo()
        #expect(try await tasks(["a", "w", "ws", "i1"]).map(\.projectID) == ["p", "q", "q", nil])
        #expect(await repository.task("a")?.sectionID == nil)
    }

    @Test("In the Inbox's rows a planned task keeps its plan, the others move")
    func intoInboxRows() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let list = try await tasks(["i1", "i2"])
        #expect(await lists.drop(try await tasks(["a", "t1", "i2"]), at: 0, in: list, heading: .inbox))
        #expect(await repository.task("a")?.projectID == nil)
        #expect(await repository.task("t1")?.due == .allDay(today))
        #expect(try await order(["i1", "i2"]) == ["i2", "i1"])
    }

    @Test("Completed tasks stay; a drop of nothing else does nothing")
    func completed() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let done = try await tasks(["done", "done"])
        #expect(!(await lists.drop(done, onProject: "q")))
        #expect(!(await lists.drop(done, onDay: tomorrow)))
        #expect(!(await lists.drop(done, at: 0, in: try await tasks(["a"]), heading: .section("p", nil))))
        #expect(lists.undo.toast == nil)
    }

    // MARK: - Day order

    @Test("In Today they take the place together in the day order, one Undo")
    func inToday() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = lists.today.buckets.today
        try #require(rows.map(\.id) == ["t1", "t2", "t3"])
        #expect(await lists.dropInDay([rows[0], rows[1]], at: 3, in: rows))
        #expect(await eventually { lists.today.buckets.today.map(\.id) == ["t3", "t1", "t2"] })
        #expect(lists.undo.toast?.action == .reordered)
        await lists.undo.undo()
        #expect(await eventually { lists.today.buckets.today.map(\.id) == ["t1", "t2", "t3"] })
        #expect(await repository.dayOrderSnapshot() == .none, "The sort Today had is back too")
    }

    @Test("Where they already are nothing is written")
    func inTodayUnchanged() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let rows = lists.today.buckets.today
        try #require(rows.map(\.id) == ["t1", "t2", "t3"])
        #expect(await lists.dropInDay([rows[0], rows[1]], at: 1, in: rows))
        #expect(await repository.dayOrderSnapshot() == .none)
        #expect(lists.undo.toast == nil)
    }

    @Test("At a line in another day of Upcoming: the day and the place, in the order dragged, one Undo")
    func intoAnotherDay() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let thursdayRows = rows(thursday, in: lists)
        let before = thursdayRows.map(\.id)
        try #require(before.count == 2)
        let dragged = rows(tomorrow, in: lists)
        #expect(await lists.dropInUpcoming(dragged, at: 1, in: thursdayRows, day: thursday))
        #expect(
            await eventually { rows(thursday, in: lists).map(\.id) == [before[0], "m1", "m2", before[1]] },
            "\(rows(thursday, in: lists).map(\.id))")
        #expect(try await tasks(["m1", "m2"]).allSatisfy { $0.due == .allDay(thursday) })
        #expect(lists.undo.toast?.action == .scheduled(.date(thursday)))
        await lists.undo.undo()
        #expect(await eventually { rows(tomorrow, in: lists).map(\.id) == ["m1", "m2"] })
        #expect(rows(thursday, in: lists).map(\.id) == before)
        #expect(await repository.dayOrderSnapshot() == .none)
    }

    @Test("A day's own task and one of another day land together")
    func mixedDays() async throws {
        let (lists, run) = await lists()
        defer { run.cancel() }
        let thursdayRows = rows(thursday, in: lists)
        let last = try #require(thursdayRows.last)
        let first = try #require(thursdayRows.first)
        let m1 = try #require(await repository.task("m1"))
        #expect(await lists.dropInUpcoming([m1, last], at: 0, in: thursdayRows, day: thursday))
        #expect(await eventually { rows(thursday, in: lists).map(\.id) == ["m1", last.id, first.id] })
        #expect(rows(tomorrow, in: lists).map(\.id) == ["m2"])
    }
}
