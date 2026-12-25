import Foundation
import GRDB
import Observation
import OpenTodoAPI
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoRepository
import Synchronization
import Testing

@Suite(.timeLimit(.minutes(2)))
struct LiveListObservationTests {
    @Test("Spotlight uses one date-aware account observation even with many projects")
    func spotlightObservation() async throws {
        let changes = ManualDayChanges()
        let projects = (0..<20).map { Project(id: ProjectID("project-\($0)"), name: "Synthetic \($0)") }
        let tasks = projects.map {
            TaskItem(
                id: TaskID($0.id.rawValue), title: "Synthetic task", projectID: $0.id,
                createdAt: Fixtures.referenceDate)
        }
        let h = try await Harness(.sqlite, tasks: tasks, projects: projects, dayChanges: changes.signal)
        let catalog = await firstValue(from: OpenTaskCatalog.items(of: h.repository))
        #expect(catalog?.count == tasks.count)
        #expect(changes.subscriberCount == 1)
    }

    @Test("Two windows share the Today source and receive remote edits and rollover")
    @MainActor
    func sharedToday() async throws {
        let changes = ManualDayChanges()
        let h = try await Harness(.sqlite, dayChanges: changes.signal)
        let day = CalendarDay(Fixtures.referenceDate, in: Fixtures.referenceCalendar)
        let id: TaskID = "live"
        h.server.seed(TaskItem(id: id, title: "Synthetic task", due: .allDay(day), createdAt: h.clock.now))
        await h.repository.refresh()
        let first = TaskLists(repository: h.repository).today
        let second = TaskLists(repository: h.repository).today
        let firstRun = Task { await first.run() }
        let secondRun = Task { await second.run() }
        defer {
            firstRun.cancel()
            secondRun.cancel()
        }

        #expect(await waitFor { first.hasLoaded && second.hasLoaded })
        #expect(await changes.waitForActiveSubscribers(1))
        #expect(changes.subscriberCount == 1)
        h.server.write(id, "title", .string("Remote title"), ts: 100)
        await h.repository.refresh()
        #expect(
            await waitFor {
                first.tasks.first?.title == "Remote title" && second.tasks.first?.title == "Remote title"
            })

        firstRun.cancel()
        await firstRun.value
        h.clock.advance(by: 86_400)
        changes.fire()
        #expect(await waitFor { second.sections.first?.group == .overdue })
        #expect(first.sections.first?.group == .today)

        secondRun.cancel()
        await secondRun.value
        #expect(await changes.waitForActiveSubscribers(0))
        h.server.write(id, "title", .string("While closed"), ts: 101)
        await h.repository.refresh()
        let reopened = TaskLists(repository: h.repository).today
        let reopenedRun = Task { await reopened.run() }
        defer { reopenedRun.cancel() }
        #expect(await waitFor { reopened.tasks.first?.title == "While closed" })
        #expect(changes.subscriberCount == 2)
    }

    @Test("Two windows share the subtask rows: a commit runs their query once (audit A-4)")
    func sharedSubtaskRows() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let now = Fixtures.referenceDate
        try await store.write { tx in
            try tx.upsertTask(TaskItem(id: "parent", title: "Synthetic parent", createdAt: now))
            try tx.upsertTask(TaskItem(id: "child", title: "Synthetic child", parentID: "parent", createdAt: now))
        }
        let h = try await Harness()
        let repository = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        // Every run of the subtask rows' query, on the queue's one connection.
        let runs = Mutex(0)
        try await queue.write { db in
            db.trace { event in
                if case let .statement(statement) = event, statement.sql.contains("t.parent_id IS NOT NULL AND t.id <> t.parent_id") {
                    runs.withLock { $0 += 1 }
                }
            }
        }
        let first = repository.subtaskRows()
        let second = repository.subtaskRows()
        #expect(await firstValue(from: first)?.map(\.id) == ["child"])
        #expect(await firstValue(from: second)?.map(\.id) == ["child"])
        try await Task.sleep(for: .milliseconds(100))
        runs.withLock { $0 = 0 }

        let renamed = TaskItem(id: "child", title: "Renamed child", parentID: "parent", createdAt: now)
        try await store.write { try $0.upsertTask(renamed) }
        #expect(await firstValue(from: first) { $0.first?.title == "Renamed child" } != nil)
        #expect(await firstValue(from: second) { $0.first?.title == "Renamed child" } != nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(runs.withLock { $0 } == 1)
    }

    @Test("Shared observations keep each window in its workspace")
    @MainActor
    func sharedWorkspaceRows() async throws {
        let changes = ManualDayChanges()
        let now = Fixtures.referenceDate
        let due = Due.allDay(CalendarDay(now, in: Fixtures.referenceCalendar))
        let tasks = [
            TaskItem(id: "personal", title: "Personal task", due: due, createdAt: now),
            TaskItem(id: "shared", title: "Shared task", due: due, workspaceID: "shared", createdAt: now),
        ]
        let h = try await Harness(.sqlite, tasks: tasks, dayChanges: changes.signal)
        let directory = [
            Workspace(id: "personal", name: "Personal", isDefault: true),
            Workspace(id: "shared", name: "Shared"),
        ]
        let data = try JSONEncoder().encode(directory)
        try await h.store.write { try $0.setSyncMetadata(data, for: "workspaces") }

        let choices = InMemoryWorkspaceChoiceStore(["one": "personal", "two": "shared"])
        let one = WorkspaceSelection(account: "one", store: choices)
        let two = WorkspaceSelection(account: "two", store: choices)
        let first = TaskLists(repository: WorkspaceScopedRepository(base: h.repository, selection: one)).today
        let second = TaskLists(repository: WorkspaceScopedRepository(base: h.repository, selection: two)).today
        let firstRun = Task { await first.run() }
        let secondRun = Task { await second.run() }
        defer {
            firstRun.cancel()
            secondRun.cancel()
        }

        #expect(
            await waitFor {
                first.tasks.map(\.id) == ["personal"] && second.tasks.map(\.id) == ["shared"]
            })
        one.choose("shared")
        #expect(await waitFor { first.tasks.map(\.id) == ["shared"] })
        #expect(changes.subscriberCount == 1)
    }

    @Test(
        "Spotlight keeps search-only and encrypted tasks out, and rechecks eligibility at rollover",
        arguments: StoreKind.allCases)
    @MainActor
    func spotlightEligibility(kind: StoreKind) async throws {
        let changes = ManualDayChanges()
        let now = Fixtures.referenceDate
        let day = CalendarDay(now, in: Fixtures.referenceCalendar)
        let tasks = [
            TaskItem(id: "inbox", title: " Inbox ", notes: "Synthetic note", createdAt: now),
            TaskItem(id: "hidden", title: "Someday", start: .someday, createdAt: now),
            TaskItem(
                id: "until-rollover", title: "Tomorrow", due: .allDay(day.adding(days: 1)),
                start: .someday, createdAt: now),
            TaskItem(id: "sealed", title: "enc:v1:c2VhbGVk", createdAt: now),
            TaskItem(id: "project-task", title: "Project task", start: .someday, projectID: "project", createdAt: now),
            TaskItem(id: "parent", title: "Completed parent", completedAt: now, projectID: "project", createdAt: now),
            // Open under a completed parent: in no list, so not indexed until that is open again (issue #136).
            TaskItem(id: "kept", title: "Kept", projectID: "project", parentID: "parent", createdAt: now),
            TaskItem(id: "unknown", title: "Unknown project", projectID: "unknown", createdAt: now),
            TaskItem(
                id: "dated-orphan", title: "Dated orphan", due: .allDay(day), projectID: "unknown", createdAt: now),
        ]
        let project = Project(id: "project", name: "enc:v1:c2VhbGVk")
        let h = try await Harness(kind, tasks: tasks, projects: [project], dayChanges: changes.signal)
        let snapshots = SpotlightSnapshots()
        let run = Task { await snapshots.follow(h.repository) }
        defer { run.cancel() }
        #expect(await waitFor { !snapshots.all.isEmpty })
        // The rollover below reaches only who subscribed to the day changes before it.
        #expect(await changes.waitForActiveSubscribers(1))
        let initial = try #require(snapshots.all.first)
        #expect(initial.map(\.id) == ["dated-orphan", "inbox", "project-task"])
        #expect(initial.first { $0.id == "inbox" }?.title == "Inbox")
        #expect(initial.first { $0.id == "project-task" }?.projectName == nil)

        var edited = tasks[0]
        edited.notes = "Only the note changed"
        let noteEdit = edited
        try await h.store.write { try $0.upsertTask(noteEdit) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(snapshots.all == [initial])
        var reopened = tasks[5]
        reopened.completedAt = nil
        let parent = reopened
        try await h.store.write { try $0.upsertTask(parent) }
        #expect(
            await waitFor {
                snapshots.all.last?.map(\.id) == ["dated-orphan", "inbox", "kept", "parent", "project-task"]
            })

        h.clock.advance(by: 86_400)
        changes.fire()
        #expect(await waitFor { snapshots.all.last?.contains { $0.id == "until-rollover" } == true })
        let deletedAt = h.clock.now
        try await h.store.write { try $0.setProjectDeletedAt(project.id, deletedAt) }
        #expect(await waitFor { snapshots.all.last?.contains { $0.id == "project-task" } == false })
    }

    @Test("Spotlight leaves out others' tasks while the switch is off (issue #334)", arguments: StoreKind.allCases)
    @MainActor
    func spotlightOthersTasks(kind: StoreKind) async throws {
        let now = Fixtures.referenceDate
        let tasks = [
            TaskItem(id: "mine", title: "Mine", assigneeID: "u-me", createdAt: now),
            TaskItem(id: "theirs", title: "Theirs", assigneeID: "u-alex", createdAt: now),
            TaskItem(id: "open", title: "Open", createdAt: now),
        ]
        let h = try await Harness(kind, tasks: tasks, userID: "u-me")
        let snapshots = SpotlightSnapshots()
        let run = Task { await snapshots.follow(h.repository) }
        defer { run.cancel() }
        #expect(await waitFor { snapshots.all.last?.map(\.id) == ["mine", "open"] })
        try await h.repository.setShowsOthersTasks(true)
        #expect(await waitFor { snapshots.all.last?.map(\.id) == ["mine", "open", "theirs"] })
    }

    @Test("Projected search matches notes and detail loads them before editing")
    @MainActor
    func projectedDetail() async throws {
        let now = Fixtures.referenceDate
        let task = TaskItem(id: "note", title: "Synthetic title", notes: "Example needle", createdAt: now)
        let h = try await Harness(.sqlite, tasks: [task])
        let results = try #require(await firstValue(from: h.repository.searchRows("need")))
        let row = try #require(results.first)
        #expect(row.id == task.id)
        // The row carries the start of the note for its preview (issue #384); the detail
        // still waits for the whole task.
        #expect(row.notes == task.notes)
        let detail = TaskLists(repository: h.repository).detailModel(row.id, initialTask: row)
        #expect(detail.task == nil)
        let run = Task { await detail.run() }
        defer { run.cancel() }
        #expect(await waitFor { detail.notesDraft == task.notes })
    }

    @Test("Task detail follows origin changes through the workspace repository without writing",
          arguments: StoreKind.allCases)
    @MainActor
    func taskOrigin(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let task = TaskItem(id: "t", title: "Plan", createdAt: Fixtures.referenceDate)
        h.server.seed(task)
        h.server.write(task.id, "origin", .object([
            "kind": .string("email"), "title": .string("Invitation"), "id": .string("1"),
        ]), ts: 2)
        await h.repository.refresh()

        let selection = WorkspaceSelection(account: "one", store: InMemoryWorkspaceChoiceStore())
        let repository = WorkspaceScopedRepository(base: h.repository, selection: selection)
        let detail = TaskLists(repository: repository).detailModel(task.id)
        let run = Task { await detail.run() }
        defer { run.cancel() }
        #expect(await waitFor {
            guard case let .source(source) = detail.origin else { return false }
            return detail.task?.id == task.id && source.title == "Invitation" && source.webURL == nil
        })

        h.server.write(task.id, "origin", .string("enc:v1:secret"), ts: 3)
        await h.repository.refresh()
        #expect(await waitFor { detail.origin == .encrypted })
        h.server.write(task.id, "origin", .null, ts: 4)
        await h.repository.refresh()
        #expect(await waitFor { detail.origin == .absent })
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Deleting a projected row keeps its full task for undo")
    func deleteUndoFromProjectedRow() async throws {
        let now = Fixtures.referenceDate
        // Longer than the start of the note a row carries (issue #384).
        let notes = String(repeating: "Example needle ", count: 200)
        let task = TaskItem(id: "note", title: "Synthetic title", notes: notes, createdAt: now)
        let h = try await Harness(.sqlite, tasks: [task])
        let rows = try #require(await firstValue(from: h.repository.inboxRows()))
        let row = try #require(rows.first)
        #expect(row.notes != task.notes)
        #expect(notes.hasPrefix(row.notes ?? "no row notes"))
        let deletion = try await h.repository.perform(.delete(row, at: now))
        // The server can purge the tombstone before undo. The inverse then needs the
        // full payload from the time of the deletion.
        try await h.store.applyServerChanges(ServerChanges(purged: [.task(task.id)], cursor: 1))
        #expect(try await h.store.task(task.id) == nil)
        try await h.repository.undo(deletion)
        #expect(try await h.store.task(task.id)?.notes == task.notes)
    }

    /// `true` once `predicate` holds: checked now and after each change of the models it reads,
    /// which must be observable. `false` only when the test is cancelled, by the suite's time
    /// limit if the change never comes.
    ///
    /// There is no deadline of its own. It was five seconds of wall time until 2026-12-24, when
    /// they ran out in CI before the first snapshot arrived: wall time also passes while the
    /// main actor is busy with other tests and neither the snapshot nor this check has a turn.
    @MainActor
    private func waitFor(_ predicate: @escaping @MainActor () -> Bool) async -> Bool {
        for await _ in Observations({ @MainActor in predicate() }) where predicate() { return true }
        return false
    }
}

/// Every snapshot Spotlight's feed sent, in order.
@MainActor
@Observable
private final class SpotlightSnapshots {
    private(set) var all: [[TaskSummary]] = []

    /// Collects the snapshots of `repository` until the calling task is cancelled.
    func follow(_ repository: any Repository) async {
        for await items in OpenTaskCatalog.items(of: repository) { all.append(items) }
    }
}
