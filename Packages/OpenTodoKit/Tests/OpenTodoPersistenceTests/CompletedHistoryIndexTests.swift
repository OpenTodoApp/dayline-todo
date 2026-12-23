import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// The completed history only grows, so nothing that runs on every commit may scan it:
/// migration v19's indexes, and the completed counts in a stream of their own.
@Suite("Completed history: indexes and separate counts")
struct CompletedHistoryIndexTests {
    private static let now = Fixtures.referenceDate
    private static let calendar = Fixtures.referenceCalendar

    @Test("A version 18 database gets the indexes; every row, queued edit and the cursor stay")
    func migration() async throws {
        let queue = try DatabaseQueue()
        try SQLiteSchema.migrator(deviceID: { "synthetic-device" }).migrate(queue, upTo: "v18")
        let tasks = [
            TaskItem(id: "done", title: "Done", completedAt: Self.now, projectID: "p", createdAt: Self.now),
            TaskItem(id: "open", title: "Open", projectID: "p", createdAt: Self.now),
            TaskItem(id: "gone", title: "Gone", completedAt: Self.now, deletedAt: Self.now, createdAt: Self.now),
        ]
        try await queue.write { db in
            let tx = SQLiteTransaction(db: db, faultInjector: nil)
            try tx.upsertProject(Project(id: "p", name: "Garden"))
            try OlderSchema.write(db) { older in
                for task in tasks { try older.upsertTask(task) }
            }
            try db.execute(sql: "UPDATE sync_state SET cursor = 42")
            try db.execute(
                sql: """
                    INSERT INTO pending_ops (id, entity, entity_id, field, value, ts, device, status, attempts, created_at)
                    VALUES ('op', 'task', 'open', 'title', ?, 1, 'synthetic-device', 'pending', 0, 1)
                    """,
                arguments: [json("\"Open\"")])
        }
        let before = try await queue.read { try Self.rows($0) }

        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await queue.read { try Self.rows($0) } == before)
        let indexes = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = 'tasks'")
        }
        #expect(indexes.contains("tasks_completed") && indexes.contains("tasks_completed_by_project"))
        #expect(try await store.completedSnapshot(.all, limit: 10).tasks.map(\.id) == ["done"])

        // Opening it again changes nothing more.
        let reopened = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        #expect(try await reopened.appliedMigrations() == SQLiteLocalStore.knownMigrations)
    }

    /// Every column of the version 18 rows. `estimate_minutes` came with v21 (issue #68),
    /// after the migrations this test is about.
    private static func rows(_ db: Database) throws -> [String] {
        try ["tasks ORDER BY id", "pending_ops ORDER BY id", "sync_state"].flatMap { table in
            try Row.fetchAll(db, sql: "SELECT * FROM \(table)").map { row in
                row.filter { $0.0 != "estimate_minutes" }.map { "\($0.0): \($0.1)" }.joined(separator: ", ")
            }
        }
    }

    @Test("The completed counts are answered from an index alone, without reading a task row")
    func countPlan() async throws {
        let plans = try await Self.plans { db in _ = try SQLiteQueries.completedTaskCounts(db) }
        let tasks = plans.joined().filter { $0.contains(" t ") }
        #expect(tasks.count == 1 && tasks[0].contains("USING COVERING INDEX tasks_completed_by_project"), "\(plans)")
        #expect(!plans.joined().contains { $0.contains("TEMP B-TREE") }, "\(plans)")
    }

    @Test("The Completed page is read in order from an index and its total from an index alone",
        arguments: [CompletedScope.all, .project("p1")])
    func pagePlan(scope: CompletedScope) async throws {
        let plans = try await Self.plans { db in _ = try SQLiteQueries.completed(db, scope: scope, limit: 20) }
        let index = scope == .all ? "tasks_completed" : "tasks_completed_by_project"
        let tasks = plans.joined().filter { $0.contains(" t ") }
        #expect(tasks.count == 2, "The total and the page: \(plans)")
        #expect(tasks.allSatisfy { $0.contains("INDEX \(index)") }, "\(plans)")
        #expect(tasks.contains { $0.contains("COVERING INDEX \(index)") }, "The total: \(plans)")
        #expect(!plans.joined().contains { $0.contains("TEMP B-TREE") }, "Nothing is sorted: \(plans)")
    }

    @Test("Today's completed tasks are a range of the index")
    func todayPlan() async throws {
        let plans = try await Self.plans { db in
            _ = try SQLiteQueries.completedToday(db, now: Self.now, calendar: Self.calendar, dayStartMinutes: 0)
        }
        #expect(plans.joined().contains { $0.contains("INDEX tasks_completed ") && $0.contains("completed_at>?") }, "\(plans)")
    }

    @Test("The open counts, which run on every commit, read no completed task")
    func openCountsPlan() async throws {
        let plans = try await Self.plans { db in
            _ = try SQLiteQueries.openTaskCounts(db, now: Self.now, calendar: Self.calendar)
        }
        #expect(!plans.joined().contains { $0.contains("tasks_completed") || $0.contains("SCAN t") && !$0.contains("INDEX") }, "\(plans)")
    }

    /// The query plan of every statement that `body` runs, as it runs it.
    private static func plans(_ body: @escaping @Sendable (Database) throws -> Void) async throws -> [[String]] {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try await seed(store, Fixtures.sample(.english))
        return try await queue.write { db in
            let statements = Mutex<[String]>([])
            db.trace { event in
                if case let .statement(statement) = event { statements.withLock { $0.append(statement.expandedSQL) } }
            }
            try body(db)
            db.trace(options: [])
            return try statements.withLock { $0 }.filter { $0.contains("SELECT") }.map { sql in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }
            }
        }
    }

    @Test("Every store gives the completed counts of the model rule", arguments: StoreKind.allCases)
    func countsParity(kind: StoreKind) async throws {
        let store = try kind.make()
        var data = Fixtures.sample(.english)
        let home = Fixtures.SampleProject.home.id(.english)
        var skipped = TaskItem(id: "skipped", title: "Skipped", completedAt: Self.now, projectID: home, createdAt: Self.now)
        skipped.serverFacts.isSkipped = true
        var deleted = skipped
        deleted.id = "deleted"
        deleted.serverFacts.isSkipped = false
        deleted.deletedAt = Self.now
        data.tasks += [skipped, deleted]
        try await seed(store, data)

        let expected = OpenTaskCounts.completedByProject(data.tasks)
        #expect(!expected.isEmpty)
        #expect(await value(from: store.observeCompletedTaskCounts()) == expected)
        let all = try await store.openTaskCountsSnapshot(now: Self.now, calendar: Self.calendar)
        #expect(all.completedProjects == expected, "The snapshot still has both")

        let open = await value(from: store.observeOpenTaskCounts(calendar: Self.calendar, now: { Self.now }))
        #expect(open == all.withoutCompleted)
        #expect(open?.completedProjects == nil)
    }

    @Test("Completing and reopening a task changes both streams", arguments: StoreKind.allCases)
    func countsFollow(kind: StoreKind) async throws {
        let store = try kind.make()
        try await seed(store, Fixtures.sample(.english))
        let work = Fixtures.SampleProject.work.id(.english)
        let completed = store.observeCompletedTaskCounts()
        let open = store.observeOpenTaskCounts(calendar: Self.calendar, now: { Self.now })
        let before = try #require(await value(from: completed))[work] ?? 0
        #expect(await value(from: open)?.count(for: work) == 10)

        var task = try #require(try await store.task(T.teamOffsite.en))
        task.completedAt = Self.now
        try await store.write { [task] in try $0.upsertTask(task) }
        #expect(await value(from: completed) { $0[work] == before + 1 } != nil)
        #expect(await value(from: open) { $0.count(for: work) == 9 } != nil)

        task.completedAt = nil
        try await store.write { [task] in try $0.upsertTask(task) }
        #expect(await value(from: completed) { ($0[work] ?? 0) == before } != nil)
    }
}
