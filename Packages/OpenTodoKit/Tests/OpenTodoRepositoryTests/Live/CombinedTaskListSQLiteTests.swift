import Foundation
import GRDB
import OpenTodoFeatures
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
private func child(_ id: String, of parent: String) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: "Synthetic \(id)", due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
        parentID: TaskID(parent), createdAt: now)
}

/// Without a date, so that Today does not list it.
private func parent(
    _ id: String, in workspace: WorkspaceID? = nil, under parent: String? = nil, deleted: Bool = false
) -> TaskItem {
    TaskItem(
        id: TaskID(id), title: "Synthetic \(id)", deletedAt: deleted ? now : nil, parentID: parent.map { TaskID($0) },
        workspaceID: workspace, createdAt: now)
}

/// A live account with two workspaces.
private struct Account {
    let store: any LocalStore
    let repository: LiveRepository

    init(_ store: any LocalStore, _ tasks: [TaskItem]) async throws {
        self.store = store
        let h = try await Harness()
        repository = LiveRepository(
            store: store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: .init(autoSync: false), dayChanges: .never)
        try await write(tasks)
        try await setWorkspaces([personal, work])
    }

    func write(_ tasks: [TaskItem]) async throws {
        try await store.write { tx in for task in tasks { try tx.upsertTask(task) } }
    }

    /// The directory is read again after a sync run.
    func setWorkspaces(_ workspaces: [Workspace]) async throws {
        let data = try JSONEncoder().encode(workspaces)
        try await store.write { try $0.setSyncMetadata(data, for: "workspaces") }
        await repository.refresh()
    }

    func today(_ workspace: Workspace) -> AsyncStream<[TaskItem]>.Iterator {
        CombinedTaskList.rows(.today, repository: repository, workspace: workspace.id).makeAsyncIterator()
    }
}

/// Reads on until the rows are exactly `ids`: the rows passed on the way, `nil` when the
/// list ends first.
private func passed(
    _ rows: inout AsyncStream<[TaskItem]>.Iterator, until ids: Set<TaskID>
) async -> [Set<TaskID>]? {
    var passed: [Set<TaskID>] = []
    while let next = await rows.next() {
        let shown = Set(next.map(\.id))
        if shown == ids { return passed }
        passed.append(shown)
    }
    return nil
}

/// JSON, as the column's trigger needs, but no list of label IDs.
private func damage(_ id: String, in queue: DatabaseQueue) async throws {
    try await queue.write { db in
        try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]' WHERE id = ?", arguments: [id])
    }
}

/// Issue #61: the parents a combined list does not hold, on the live repository.
/// `CombinedTaskListLiveTests` (OpenTodoFeaturesTests) has the same rules on fixtures.
@Suite("Combined task lists: parents outside the list, live", .timeLimit(.minutes(1)))
struct CombinedTaskListSQLiteTests {
    @Test("The parents cost one read per level, at first and per commit", arguments: [2, 200])
    func statementCount(count: Int) async throws {
        let queue = try DatabaseQueue()
        let children = (0..<count).map { child("child-\($0)", of: "parent-\($0)") }
        let parents = (0..<count).map { parent("parent-\($0)", under: "root") }
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            [parent("root", in: work.id)] + parents + children)
        // Every read of visible tasks by ID: of a level, or of a single task.
        let reads = Mutex<[String]>([])
        try await queue.writeWithoutTransaction { db in
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                let sql = statement.sql
                let queries = ["t.id IN (SELECT value FROM json_each(", "t.id = ? AND t.deleted_at IS NULL"]
                if queries.contains(where: { sql.contains($0) }) { reads.withLock { $0.append(sql) } }
            }
        }
        var rows = account.today(work)
        #expect(await passed(&rows, until: Set(children.map(\.id))) != nil)
        #expect(reads.withLock { $0.count } == 2, "The parents, then the root")

        reads.withLock { $0 = [] }
        try await account.write([parent("root")])
        #expect(await passed(&rows, until: []) != nil)
        #expect(reads.withLock { $0.count } == 2, "The parents, then the root")
    }

    @Test("A row follows every move above it, with and without SQLite", arguments: StoreKind.allCases)
    func moves(kind: StoreKind) async throws {
        let account = try await Account(
            kind.make(),
            [
                parent("root", in: work.id), parent("other", in: work.id), parent("parent", under: "root"),
                child("child", of: "parent"), child("own", of: "other"),
            ])
        var inWork = account.today(work)
        var inPersonal = account.today(personal)
        #expect(await passed(&inWork, until: ["child", "own"]) != nil)
        #expect(await passed(&inPersonal, until: []) != nil)

        // The grandparent leaves the workspace.
        try await account.write([parent("root")])
        #expect(await passed(&inWork, until: ["own"]) != nil)
        #expect(await passed(&inPersonal, until: ["child"]) != nil)
        // The parent moves below a task that was not needed for this row before.
        try await account.write([parent("parent", under: "other")])
        #expect(await passed(&inWork, until: ["child", "own"]) != nil)
        #expect(await passed(&inPersonal, until: []) != nil)
        // Without its parent, the row's own workspace decides: the default one.
        try await account.write([parent("parent", under: "other", deleted: true)])
        #expect(await passed(&inWork, until: ["own"]) != nil)
        #expect(await passed(&inPersonal, until: ["child"]) != nil)
    }

    @Test("A damaged parent leaves out its own rows only, and holds up no revocation")
    func damagedParent() async throws {
        let queue = try DatabaseQueue()
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            [parent("good", in: work.id), parent("bad", in: work.id), child("a", of: "good"), child("b", of: "bad")])
        try await damage("bad", in: queue)
        var inWork = account.today(work)
        var inPersonal = account.today(personal)
        let before = try #require(await passed(&inWork, until: ["a"]))
        #expect(before.allSatisfy { $0.isEmpty }, "Never with the row of the damaged parent")
        #expect(await passed(&inPersonal, until: []) == [], "Nor in the default workspace")

        try await account.write([parent("bad", in: work.id)])
        #expect(await passed(&inWork, until: ["a", "b"]) == [])
        // Its last workspace no longer counts once the parent cannot be read.
        try await damage("bad", in: queue)
        #expect(await passed(&inWork, until: ["a"]) == [])

        try await account.setWorkspaces([personal, Workspace(id: "ws-new", name: "New")])
        #expect(await passed(&inWork, until: []) == [])
    }

    @Test("A new parent does not take the other rows off the list, and all are followed afterwards")
    func newParent() async throws {
        let account = try await Account(
            StoreKind.sqlite.make(), [parent("first", in: work.id), child("a", of: "first")])
        var rows = account.today(work)
        #expect(await passed(&rows, until: ["a"]) != nil)

        try await account.write([parent("second", in: work.id), child("b", of: "second")])
        let between = try #require(await passed(&rows, until: ["a", "b"]))
        #expect(between.allSatisfy { $0 == ["a"] }, "\(between)")

        try await account.write([parent("first")])
        #expect(await passed(&rows, until: ["b"]) != nil)
    }

    @Test("The parents are observed only while a row needs them and the list is read")
    func termination() async throws {
        let queue = try DatabaseQueue()
        let account = try await Account(
            SQLiteLocalStore(writer: queue, faultInjector: nil),
            [parent("bad", in: work.id), child("child", of: "bad")])
        try await damage("bad", in: queue)
        // Only the observation of the parents reads the damaged task, so the health tells
        // whether it runs.
        func isObserved(_ expected: Bool) async -> Bool {
            let health = account.repository.localDataHealth()
            return await firstValue(from: health) { ($0.unreadableTaskCount == 1) == expected } != nil
        }
        let rows = CombinedTaskList.rows(.today, repository: account.repository, workspace: work.id)
        let reader = Task { for await _ in rows {} }
        #expect(await isObserved(true))

        var done = child("child", of: "bad")
        done.completedAt = now
        try await account.write([done])
        #expect(await isObserved(false))
        try await account.write([child("child", of: "bad")])
        #expect(await isObserved(true))

        reader.cancel()
        await reader.value
        #expect(await isObserved(false))
    }

    @Test("The 64th parent decides the workspace, the 65th does not", arguments: StoreKind.allCases, [64, 65])
    func depth(kind: StoreKind, level: Int) async throws {
        let parents = (1...66).map { number in
            parent("level-\(number)", in: number == level ? work.id : nil, under: "level-\(number + 1)")
        }
        let account = try await Account(kind.make(), parents + [child("child", of: "level-1")])
        var rows = account.today(level == 64 ? work : personal)
        #expect(await passed(&rows, until: ["child"]) != nil)
    }
}
