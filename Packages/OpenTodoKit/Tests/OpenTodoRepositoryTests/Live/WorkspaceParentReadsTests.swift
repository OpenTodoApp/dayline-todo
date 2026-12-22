import Foundation
import GRDB
@testable import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
import OpenTodoRepository
import Synchronization
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true)
private let work = Workspace(id: "ws-work", name: "Work")
private let now = Fixtures.referenceDate

/// Due today, so that Today lists it; it belongs where its parent does.
private func child(_ id: String, of parent: String, title: String = "Synthetic child") -> TaskItem {
    TaskItem(
        id: TaskID(id), title: title, due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
        parentID: TaskID(parent), createdAt: now)
}

/// Without a date, so that Today does not list it.
private func parent(
    _ id: String, in workspace: WorkspaceID? = nil, under parent: String? = nil, project: ProjectID? = nil,
    completed: Bool = false, deleted: Bool = false
) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: "Synthetic parent", completedAt: completed ? now : nil, deletedAt: deleted ? now : nil,
        projectID: project, parentID: parent.map { TaskID($0) }, workspaceID: workspace, createdAt: now)
}

private func scope(_ workspace: Workspace, projects: [Project] = []) -> WorkspaceScope {
    WorkspaceScope(workspaces: [personal, work], projects: projects, chosen: workspace.id)
}

/// A live account with two workspaces.
private struct Account {
    let store: any LocalStore
    let repository: LiveRepository

    init(_ store: any LocalStore, _ tasks: [TaskItem], projects: [Project] = []) async throws {
        self.store = store
        let h = try await Harness()
        repository = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        let directory = try JSONEncoder().encode([personal, work])
        try await store.write { tx in
            for project in projects { try tx.upsertProject(project) }
            for task in tasks { try tx.upsertTask(task) }
            try tx.setSyncMetadata(directory, for: "workspaces")
        }
    }

    func write(_ tasks: [TaskItem]) async throws {
        try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }
    }
}

/// Today of one workspace, as a window reads it.
private struct TodayList {
    private let repository: WorkspaceScopedRepository
    private var rows: AsyncStream<TodayBuckets>.Iterator

    init(_ account: Account, _ workspace: Workspace) {
        let choices = InMemoryWorkspaceChoiceStore(["one": workspace.id])
        repository = WorkspaceScopedRepository(
            base: account.repository, selection: WorkspaceSelection(account: "one", store: choices))
        rows = repository.today().makeAsyncIterator()
    }

    /// Reads on until the rows are exactly `ids`; `false` when the list ends first.
    mutating func reaches(_ ids: Set<TaskID>) async -> Bool {
        // The streams end with the repository.
        defer { withExtendedLifetime(repository) {} }
        while let next = await rows.next() {
            if Set(next.all.map(\.id)) == ids { return true }
        }
        return false
    }
}

/// Reads of visible tasks by ID: of a whole level, or of a single task.
private struct Reads: Equatable {
    var levels = 0
    var single = 0
}

private final class ReadTrace: Sendable {
    private let reads = Mutex(Reads())

    func start(on queue: DatabaseQueue) async throws {
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                let sql = statement.sql
                self.reads.withLock { reads in
                    if sql.contains("t.id IN (SELECT value FROM json_each(") { reads.levels += 1 }
                    if sql.contains("t.id = ? AND t.deleted_at IS NULL") { reads.single += 1 }
                }
            }
        }
    }

    /// The reads since the last call.
    func take() -> Reads {
        reads.withLock { reads in
            defer { reads = Reads() }
            return reads
        }
    }
}

/// Issue #61: the parents a workspace's list does not hold, on the live repository.
/// `CombinedTaskListSQLiteTests` has the lists of several servers. Invented data only.
@Suite("Workspace lists: parents outside the list, live", .timeLimit(.minutes(1)))
struct WorkspaceParentReadsTests {
    @Test("Any number of parents costs one read per level, and none after the answer", arguments: [1, 2, 200])
    func readsPerLevel(count: Int) async throws {
        let queue = try DatabaseQueue()
        let children = (0..<count).map { child("child-\($0)", of: "parent-\($0)") }
        let parents = (0..<count).map { parent("parent-\($0)", under: "root") }
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            [parent("root", in: work.id)] + parents + children)
        let trace = ReadTrace()
        try await trace.start(on: queue)

        let found = await ParentResolver(base: account.repository).parents(of: children, in: scope(work))
        #expect(Set(found.keys) == Set(parents.map(\.id)).union(["root"]))
        #expect(trace.take() == (count == 1 ? Reads(single: 2) : Reads(levels: 2)), "The parents, then the root")
        #expect(scope(work).tasks(children, parents: found) == children)
        #expect(scope(personal).tasks(children, parents: found).isEmpty)

        try await account.write([parent("root")])
        #expect(trace.take() == Reads(), "Nothing is observed any more")
    }

    @Test(
        "Missing, deleted, hidden, filed, listed and circular parents, with and without SQLite",
        arguments: StoreKind.allCases)
    func rules(kind: StoreKind) async throws {
        let listed = [
            child("live-child", of: "live"), child("done-child", of: "done"), child("deleted-child", of: "deleted"),
            child("hidden-child", of: "hidden"), child("missing-child", of: "missing"),
            child("filed-child", of: "filed"), child("ring-child", of: "ring-1"),
            // Up to a task the list holds, directly and through one it does not.
            child("near", of: "live-child"), child("far", of: "between"),
        ]
        let account = try await Account(
            try await kind.make(),
            listed + [
                parent("live", in: work.id), parent("done", in: work.id, completed: true),
                parent("deleted", in: work.id, deleted: true), parent("hidden", in: work.id, project: "gone"),
                parent("filed", under: "above", project: "website"), parent("above"),
                parent("ring-1", in: work.id, under: "ring-2"), parent("ring-2", in: work.id, under: "ring-1"),
                parent("between", under: "live-child"),
            ],
            projects: [
                Project(id: "website", name: "Synthetic", workspaceID: work.id), Project(id: "gone", name: "Synthetic"),
            ])
        try await account.store.write { try $0.setProjectDeletedAt("gone", now) }
        let projects = try await account.repository.currentProjects()

        let found = await ParentResolver(base: account.repository)
            .parents(of: listed, in: scope(work, projects: projects))
        // Nothing above a task whose project decides: a drag checks every parent it gets.
        #expect(Set(found.keys) == ["live", "done", "filed", "ring-1", "ring-2", "between"])
        let inWork = scope(work, projects: projects).tasks(listed, parents: found)
        #expect(
            Set(inWork.map(\.id)) == ["live-child", "done-child", "filed-child", "ring-child", "near", "far"])
        let inPersonal = scope(personal, projects: projects).tasks(listed, parents: found)
        #expect(Set(inPersonal.map(\.id)) == ["deleted-child", "hidden-child", "missing-child"])
    }

    @Test("The 64th parent decides the workspace, the 65th does not", arguments: StoreKind.allCases, [64, 65])
    func depth(kind: StoreKind, level: Int) async throws {
        let chain = (1...66).map { number in
            parent("level-\(number)", in: number == level ? work.id : nil, under: "level-\(number + 1)")
        }
        // Two parents, so that they are read together.
        let listed = [child("deep", of: "level-1"), child("flat", of: "other")]
        let account = try await Account(try await kind.make(), chain + [parent("other")] + listed)

        let found = await ParentResolver(base: account.repository).parents(of: listed, in: scope(work))
        #expect(Set(found.keys) == Set(chain.prefix(64).map(\.id)).union(["other"]))
        #expect(scope(work).tasks(listed, parents: found).map(\.id) == (level == 64 ? ["deep"] : []))
    }

    @Test(
        "Each workspace lists its own subtasks, and reads moved parents at the next update",
        arguments: StoreKind.allCases)
    func partition(kind: StoreKind) async throws {
        let account = try await Account(
            try await kind.make(),
            [
                parent("at-work", in: work.id), parent("at-home"), parent("moving", under: "at-work"),
                child("a", of: "at-work"), child("b", of: "at-home"), child("c", of: "moving"),
            ])
        var inWork = TodayList(account, work)
        var inPersonal = TodayList(account, personal)
        #expect(await inWork.reaches(["a", "c"]))
        #expect(await inPersonal.reaches(["b"]))

        // A changed row updates the list, which reads the parents again.
        try await account.write([parent("moving", under: "at-home"), child("c", of: "moving", title: "Synthetic 2")])
        #expect(await inWork.reaches(["a"]))
        #expect(await inPersonal.reaches(["b", "c"]))
        // Without its parent, the row's own workspace decides: the default one.
        try await account.write([
            parent("at-work", in: work.id, deleted: true), child("a", of: "at-work", title: "Synthetic 2"),
        ])
        #expect(await inWork.reaches([]))
        #expect(await inPersonal.reaches(["a", "b", "c"]))
    }

    @Test("A damaged parent leaves the batch usable and comes back once repaired")
    func damagedParent() async throws {
        let queue = try DatabaseQueue()
        let children = [child("a", of: "good"), child("b", of: "bad")]
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            [parent("good", in: work.id), parent("bad", in: work.id)] + children)
        // JSON, as the column's trigger needs, but no list of label IDs.
        try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = 'bad'")
        }
        let trace = ReadTrace()
        try await trace.start(on: queue)
        let resolver = ParentResolver(base: account.repository)

        #expect(await resolver.parents(of: children, in: scope(work)).keys.map(\.rawValue) == ["good"])
        #expect(trace.take() == Reads(levels: 1))
        #expect(await resolver.parents(of: children, in: scope(work)).keys.map(\.rawValue) == ["good"])
        #expect(trace.take() == Reads(levels: 1), "A damaged row does not disable batching")
        let health = account.repository.localDataHealth()
        #expect(await firstValue(from: health) { $0 == .healthy } != nil)

        try await account.write([parent("bad", in: work.id)])
        let repaired = await resolver.parents(of: children, in: scope(work))
        #expect(Set(repaired.keys) == ["good", "bad"])
        #expect(trace.take() == Reads(levels: 1))
    }

    @Test("A cancelled list does not wait for a busy database, and reads nothing afterwards")
    func cancellation() async throws {
        let queue = try DatabaseQueue()
        let children = [child("a", of: "first"), child("b", of: "second")]
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            [parent("first", in: work.id), parent("second", in: work.id)] + children)
        let trace = ReadTrace()
        try await trace.start(on: queue)
        let busy = DispatchSemaphore(value: 0)
        queue.asyncWriteWithoutTransaction { _ in busy.wait() }

        let resolver = ParentResolver(base: account.repository)
        let read = Task { await resolver.parents(of: children, in: scope(work)) }
        // Long enough to be waiting for the database; cancelled before that, it reads nothing either.
        try await Task.sleep(for: .milliseconds(50))
        read.cancel()
        #expect(await read.value.isEmpty)

        busy.signal()
        try await account.write([parent("first")])
        #expect(trace.take() == Reads())
    }
}
