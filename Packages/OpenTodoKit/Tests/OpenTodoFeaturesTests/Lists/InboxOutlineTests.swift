import Foundation
import Observation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// The Inbox's outline (``InboxModel/outline(in:)``): worked out once per state of the Inbox and
/// of the window's subtasks and open branches, with the rows of a new ``TaskTree`` outline after
/// every change. `DAYLINE_LARGE_ACCOUNT=1` measures 10,000 tasks instead of 40 and prints the
/// time of a read on this machine (a test process in a debug build, not a frame time).
@Suite("Inbox: one outline per state")
@MainActor
struct InboxOutlineTests {
    private nonisolated static let now = Fixtures.referenceDate

    /// `count` Inbox tasks, each fourth one with an open, a completed and a nested subtask.
    private static func tasks(count: Int) -> [TaskItem] {
        (0..<count).flatMap { index -> [TaskItem] in
            func task(_ id: String, parent: String? = nil, completed: Bool = false, position: Int) -> TaskItem {
                TaskItem(
                    id: TaskID(id), title: id, completedAt: completed ? now : nil,
                    parentID: parent.map { TaskID($0) }, createdAt: now, position: Double(position))
            }
            let id = "inbox-\(index)"
            guard index.isMultiple(of: 4) else { return [task(id, position: index)] }
            return [
                task(id, position: index), task("\(id)-open", parent: id, position: 0),
                task("\(id)-done", parent: id, completed: true, position: 1),
                task("\(id)-nested", parent: "\(id)-open", position: 0),
            ]
        }
    }

    private static func repository(count: Int) -> FixtureRepository {
        FixtureRepository(tasks: tasks(count: count), calendar: Fixtures.referenceCalendar, now: { now })
    }

    /// A window that shows every task and subtask of `repository`, still observing.
    private func loaded(
        _ repository: FixtureRepository, count: Int
    ) async throws -> (TaskLists, Task<Void, Never>) {
        let (lists, run) = makeLists(repository)
        let loaded = await eventually {
            let first = lists.inbox.outline(in: lists.tree).rows.first { $0.id == "inbox-0" }
            return lists.inbox.tasks.count >= count && first?.total == 2
        }
        if !loaded { run.cancel() }
        try #require(loaded)
        return (lists, run)
    }

    private struct Shown: Equatable {
        var task: TaskItem
        var depth: Int
        var done: Int
        var total: Int
        var expanded: Bool

        init(_ row: TaskTree.Row) {
            (task, depth, done, total, expanded) = (row.task, row.depth, row.done, row.total, row.expanded)
        }
    }

    /// The kept outline and ``TaskLists/inboxRows`` are what a new outline of now gives.
    private func expectCurrent(
        _ lists: TaskLists, _ comment: Comment, sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let new = lists.tree.rows(lists.inbox.tasks)
        let kept = lists.inbox.outline(in: lists.tree)
        #expect(kept.rows.map(Shown.init) == new.map(Shown.init), comment, sourceLocation: sourceLocation)
        #expect(kept.tasks == new.map(\.task), comment, sourceLocation: sourceLocation)
        #expect(lists.inboxRows == new.map(\.task), comment, sourceLocation: sourceLocation)
    }

    @Test("Reading again works nothing out; each change works it out once more")
    func buildsOncePerState() async throws {
        let repository = Self.repository(count: 12)
        let (lists, run) = try await loaded(repository, count: 12)
        defer { run.cancel() }
        func builds(_ change: () -> Void = {}) -> Int {
            let before = lists.inbox.outlineBuilds
            change()
            for _ in 0..<5 { _ = (lists.inboxRows, lists.inbox.outline(in: lists.tree)) }
            return lists.inbox.outlineBuilds - before
        }
        _ = lists.inboxRows
        #expect(builds() == 0)
        expectCurrent(lists, "collapsed")

        #expect(builds { lists.tree.toggle("inbox-0") } == 1)
        #expect(lists.inboxRows.map(\.id).prefix(2) == ["inbox-0", "inbox-0-open"])
        #expect(builds { lists.tree.toggle("inbox-0-open") } == 1)
        #expect(lists.inboxRows.map(\.id).prefix(3) == ["inbox-0", "inbox-0-open", "inbox-0-nested"])
        expectCurrent(lists, "open down to the nested subtask")
        #expect(builds { lists.tree.toggle("inbox-0") } == 1)
        #expect(!lists.inboxRows.contains { $0.id == "inbox-0-open" })
        expectCurrent(lists, "closed again")

        // The same subtasks once more: nothing to work out. One of them renamed: once.
        var subtasks = Self.tasks(count: 12).filter { $0.parentID != nil }
        lists.tree.update(subtasks)
        _ = lists.inboxRows
        #expect(builds { lists.tree.update(subtasks) } == 0)
        subtasks[0].title = "Renamed on another device"
        #expect(builds { lists.tree.update(subtasks) } == 1)
        expectCurrent(lists, "a subtask renamed")
    }

    @Test("Changes of the Inbox itself show at once: renamed, added, completed, planned")
    func followsTheInbox() async throws {
        let repository = Self.repository(count: 12)
        let (lists, run) = try await loaded(repository, count: 12)
        defer { run.cancel() }
        lists.tree.toggle("inbox-0")
        _ = lists.inboxRows

        var renamed = try #require(await repository.task("inbox-1"))
        renamed.title = "Renamed on another device"
        await repository.receiveRevision(renamed)
        #expect(await eventually { lists.inboxRows.contains { $0.title == "Renamed on another device" } })
        expectCurrent(lists, "a task renamed")

        let added = TaskItem(id: "added", title: "Added", createdAt: Self.now, position: 100)
        _ = try await repository.perform(.create(id: "create-added", task: added))
        #expect(await eventually { lists.inboxRows.contains { $0.id == "added" } })
        expectCurrent(lists, "a task added")

        let open = try #require(await repository.task("inbox-0-open"))
        #expect(await lists.undo.perform(.complete(open, at: Self.now), action: .completed(title: open.title)))
        #expect(await eventually { lists.inbox.outline(in: lists.tree).rows.first { $0.id == "inbox-0" }?.done == 2 })
        #expect(!lists.inboxRows.contains { $0.id == "inbox-0-open" })
        expectCurrent(lists, "a subtask completed")

        var planned = try #require(await repository.task("inbox-2"))
        planned.due = .allDay(CalendarDay(Self.now, in: Fixtures.referenceCalendar))
        await repository.receiveRevision(planned)
        #expect(await eventually { !lists.inboxRows.contains { $0.id == "inbox-2" } })
        expectCurrent(lists, "a task planned")
    }

    @Test("A view that reads the kept outline is told of the next change", arguments: [true, false])
    func observesWhenKept(branch: Bool) async throws {
        let repository = Self.repository(count: 8)
        let (lists, run) = try await loaded(repository, count: 8)
        defer { run.cancel() }
        _ = lists.inboxRows
        let builds = lists.inbox.outlineBuilds
        let told = Mutex(false)
        withObservationTracking {
            _ = lists.inbox.outline(in: lists.tree)
        } onChange: {
            told.withLock { $0 = true }
        }
        #expect(lists.inbox.outlineBuilds == builds, "Kept, not worked out")
        if branch {
            lists.tree.toggle("inbox-0")
        } else {
            var task = try #require(await repository.task("inbox-1"))
            task.title = "Renamed on another device"
            await repository.receiveRevision(task)
        }
        #expect(await eventually { told.withLock { $0 } })
    }

    @Test("Each window keeps its own outline, and another tree never gets a kept one")
    func windows() async throws {
        let repository = Self.repository(count: 8)
        let (first, firstRun) = try await loaded(repository, count: 8)
        defer { firstRun.cancel() }
        let (second, secondRun) = try await loaded(repository, count: 8)
        defer { secondRun.cancel() }
        first.tree.toggle("inbox-0")
        #expect(first.inboxRows.contains { $0.id == "inbox-0-open" })
        #expect(!second.inboxRows.contains { $0.id == "inbox-0-open" })
        // Without subtasks, whatever its count of changes is.
        #expect(first.inbox.outline(in: TaskTree()).rows.allSatisfy { $0.total == 0 })
        expectCurrent(first, "after another tree")
    }

    @Test("Outline work of repeated reads of an unchanged Inbox")
    func repeatedReads() async throws {
        let large = ProcessInfo.processInfo.environment["DAYLINE_LARGE_ACCOUNT"] == "1"
        let count = large ? 10_000 : 40
        let reads = 20
        let (lists, run) = try await loaded(Self.repository(count: count), count: count)
        run.cancel()
        await run.value
        lists.tree.toggle("inbox-0")

        let clock = ContinuousClock()
        var built = lists.tree.rowsBuilt
        var before: [TaskItem] = []
        let beforeTime = clock.measure {
            for _ in 0..<reads { before = lists.tree.rows(lists.inbox.tasks).map(\.task) }
        }
        #expect(lists.tree.rowsBuilt - built == reads)
        built = lists.tree.rowsBuilt
        var after: [TaskItem] = []
        let afterTime = clock.measure { for _ in 0..<reads { after = lists.inboxRows } }
        #expect(lists.tree.rowsBuilt - built == 1)
        #expect(after == before)
        print(
            "PERF Inbox, \(count) tasks, \(after.count) rows, \(reads) reads: \(reads) outlines before, 1 after"
                + (large ? ", \(beforeTime / reads) and \(afterTime / reads) per read" : ""))
    }
}
