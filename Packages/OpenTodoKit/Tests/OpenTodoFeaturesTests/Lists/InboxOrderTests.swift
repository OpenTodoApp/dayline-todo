import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

private let now = Fixtures.referenceDate
private let steps: [ManualOrder.Step] = [.up, .down, .top, .bottom, .index(1)]

/// The Inbox as Move Up and Move Down order it (``InboxModel/headingOrder``): worked out once per
/// state of the Inbox, while each row used to plan both moves among all tasks. What the rows
/// offer, and where a move goes, must stay the same.
@Suite("Inbox: one order per state")
@MainActor
struct InboxOrderTests {
    private static func task(
        _ id: TaskID, project: ProjectID? = nil, section: SectionID? = nil, parent: TaskID? = nil, at position: Double
    ) -> TaskItem {
        TaskItem(
            id: id, title: id.rawValue, projectID: project, sectionID: section, parentID: parent, createdAt: now,
            position: position)
    }

    /// "c" still names a section of a project it has left: it is a row of the Inbox like the
    /// others. "a-sub" is one too, shown only while "a" is open, and "w" is in a project.
    private let repository = FixtureRepository(
        projects: [Project(id: "p", name: "Work", position: 1)],
        tasks: [
            task("a", at: 1_000), task("b", at: 2_000), task("c", section: "s", at: 3_000), task("d", at: 4_000),
            task("a-sub", parent: "a", at: 1_500), task("w", project: "p", at: 1_000),
        ],
        calendar: Fixtures.referenceCalendar, now: { now })

    private func window() async throws -> (TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let loaded = await eventually { lists.projects.hasLoaded && lists.inbox.tasks.count == 5 }
        if !loaded { run.cancel() }
        try #require(loaded)
        return (lists, run)
    }

    /// Every row, and a task that is none, gets the answers of a plan of each move.
    private func expectPlanned(_ lists: TaskLists, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let (order, tasks) = (lists.inbox.headingOrder, lists.inbox.tasks)
        #expect(order.rows == tasks, sourceLocation: sourceLocation)
        for task in tasks + [try #require(await repository.task("w"))] {
            #expect(order.contains(task.id) == tasks.contains { $0.id == task.id }, sourceLocation: sourceLocation)
            for step in steps {
                #expect(
                    lists.canReorder(task, in: order, step) == lists.canReorder(task, in: tasks, step),
                    "\(task.id) \(step)", sourceLocation: sourceLocation)
            }
        }
    }

    @Test("All tasks are one heading, also one that still names a section")
    func edges() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let (order, tasks) = (lists.inbox.headingOrder, lists.inbox.tasks)
        #expect(order.rows.map(\.id) == ["a", "a-sub", "b", "c", "d"])
        #expect(tasks.map { lists.canReorder($0, in: order, .up) } == [false, true, true, true, true])
        #expect(tasks.map { lists.canReorder($0, in: order, .down) } == [true, true, true, true, false])
        try await expectPlanned(lists)
    }

    @Test("Worked out once per state, for any number of rows, and again after a move")
    func oncePerState() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let start = lists.inbox.headingOrderBuilds
        for _ in 0..<5 { try await expectPlanned(lists) }
        #expect(lists.inbox.headingOrderBuilds - start <= 1)
        let kept = lists.inbox.headingOrderBuilds
        lists.tree.toggle("a")
        #expect(lists.inboxRows.map(\.id) == ["a", "a-sub", "b", "c", "d"])
        try await expectPlanned(lists)
        #expect(lists.inbox.headingOrderBuilds == kept, "An open branch changes no order")

        // To the first place: "b" is then the row that cannot go up.
        let b = try #require(await repository.task("b"))
        #expect(await lists.reorder(b, in: lists.inbox.headingOrder.rows, .top))
        #expect(await eventually { lists.inbox.tasks.map(\.id) == ["b", "a", "a-sub", "c", "d"] })
        let moved = try #require(lists.inbox.tasks.first)
        #expect(!lists.canReorder(moved, in: lists.inbox.headingOrder, .up))
        try await expectPlanned(lists)
        #expect(lists.inbox.headingOrderBuilds > kept)
    }

    @Test("A view that reads the kept order is told of the next change")
    func observesWhenKept() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        _ = lists.inbox.headingOrder
        let builds = lists.inbox.headingOrderBuilds
        let told = Mutex(false)
        withObservationTracking {
            _ = lists.inbox.headingOrder
        } onChange: {
            told.withLock { $0 = true }
        }
        #expect(lists.inbox.headingOrderBuilds == builds, "Kept, not worked out")
        var planned = try #require(await repository.task("d"))
        planned.due = .allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
        await repository.receiveRevision(planned)
        #expect(await eventually { told.withLock { $0 } && lists.inbox.tasks.last?.id == "c" })
        // "c" is the last one now, and "d" is no row any more.
        let c = try #require(lists.inbox.tasks.last)
        #expect(!lists.canReorder(c, in: lists.inbox.headingOrder, .down))
        #expect(!lists.inbox.headingOrder.contains("d"))
        try await expectPlanned(lists)
    }

    @Test("A completed or deleted task moves nowhere, also while the order still lists it")
    func closedTask() async throws {
        let (lists, run) = try await window()
        defer { run.cancel() }
        let order = lists.inbox.headingOrder
        var closed = try #require(await repository.task("b"))
        closed.completedAt = now
        for step in steps { #expect(!lists.canReorder(closed, in: order, step)) }
        closed.completedAt = nil
        closed.deletedAt = now
        for step in steps { #expect(!lists.canReorder(closed, in: order, step)) }
    }
}
