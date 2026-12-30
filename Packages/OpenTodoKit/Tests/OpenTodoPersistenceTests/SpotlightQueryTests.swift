import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Spotlight's query runs again after every change of a task, so it reads the open tasks only,
/// never the completed history, and still gives them by ID.
@Suite("Spotlight query")
struct SpotlightQueryTests {
    private static let now = Fixtures.referenceDate
    private static let calendar = Fixtures.referenceCalendar
    private static let index = " INDEXED BY tasks_open_by_project"

    // MARK: Contents

    @Test(
        "Every store gives the listed tasks by ID, whatever their project, position and age",
        arguments: StoreKind.allCases)
    func orderAndExclusions(kind: StoreKind) async throws {
        let store = try kind.make()
        let today = CalendarDay(Self.now, in: Self.calendar)
        func task(
            _ id: TaskID, _ title: String = "Synthetic", project: ProjectID? = nil, parent: TaskID? = nil,
            due: CalendarDay? = nil, completed: Bool = false, deleted: Bool = false, position: Double = 1
        ) -> TaskItem {
            var task = TaskItem(
                id: id, title: title, due: due.map(Due.allDay), projectID: project, parentID: parent,
                createdAt: Self.now, position: position)
            if completed { task.completedAt = Self.now }
            if deleted { task.deletedAt = Self.now }
            return task
        }
        // Neither the order they are written in nor that of the index (project, position) is by ID.
        let tasks = [
            task("f", project: "z-late", position: 1), task("b", position: 9),
            task("d", project: "unknown", due: today), task("a", project: "z-late", position: 5),
            task("e", position: 2), task("c", project: "a-early"),
            // None of these leaves the app.
            task("a-done", completed: true), task("a-gone", deleted: true), task("b-archived", project: "archive"),
            task("c-trashed", project: "trash", due: today), task("d-unknown", project: "unknown"),
            task("e-kept", parent: "a-done"), task("f-secret", "enc:v1:c2VjcmV0"),
        ]
        try await store.write { tx in
            try tx.upsertProject(Project(id: "z-late", name: "Late", position: 1))
            try tx.upsertProject(Project(id: "a-early", name: "Early", position: 2))
            try tx.upsertProject(Project(id: "archive", name: "Archive", position: 3, isArchived: true))
            try tx.upsertProject(Project(id: "trash", name: "Trash", position: 4))
            for task in tasks { try tx.upsertTask(task) }
            try tx.setProjectDeletedAt("trash", Self.now)
        }

        let shown = try #require(
            await value(from: store.observeSpotlightTasks(calendar: Self.calendar, now: { Self.now })))
        #expect(shown.map(\.id) == ["a", "b", "c", "d", "e", "f"])
        let projects: [String?] = ["Late", nil, "Early", nil, nil, "Late"]
        #expect(shown.map(\.projectName) == projects)
    }

    // MARK: Work

    @Test("Only the open tasks are read, through their index")
    func plan() async throws {
        let queue = try DatabaseQueue()
        try await Self.fill(queue, count: 100, openPercent: 30)
        try await queue.read { db in
            let sql = try Self.statement(db)
            let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }
            let tasks = plan.filter { $0.contains(" t ") }
            #expect(tasks.count == 1 && tasks[0].contains("INDEX tasks_open_by_project"), "\(plan)")
        }
    }

    @Test("It returns the rows that reading every task by ID does, in the same order", arguments: [2, 30, 95])
    func sameRows(openPercent: Int) async throws {
        let queue = try DatabaseQueue()
        try await Self.fill(queue, count: 1_000, openPercent: openPercent)
        try await queue.read { db in
            let sql = try Self.statement(db)
            let rows = try Row.fetchAll(db, sql: sql)
            let everyTask = try Row.fetchAll(db, sql: Self.readingEveryTask(sql))
            #expect(!rows.isEmpty)
            #expect(rows == everyTask)
        }
    }

    // MARK: Measurement

    /// Process CPU time, so other work on the machine counts little. Run it alone (`--filter`).
    @Test(
        "CPU time against reading every task by ID",
        .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_SPOTLIGHT_TIMING"] == "1"))
    func timing() async throws {
        let accounts = [(1_000, 40), (1_000, 95), (12_000, 33), (12_000, 90), (50_000, 20), (30_000, 2)]
        for (count, openPercent) in accounts {
            let url = try TemporaryDatabase.makeURL()
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            let queue = try DatabaseQueue(path: url.path)
            try await Self.fill(queue, count: count, openPercent: openPercent)
            try await queue.read { db in
                func milliseconds(_ body: () throws -> Void) throws -> Double {
                    let start = clock()
                    try body()
                    return Double(clock() - start) / 1_000
                }
                func read(_ sql: String) throws {
                    let rows = try Row.fetchCursor(db, sql: sql)
                    while try rows.next() != nil {}
                }
                let sql = try Self.statement(db)
                let everyTask = Self.readingEveryTask(sql)
                var before: [Double] = []
                var after: [Double] = []
                var whole: [Double] = []
                for round in 0..<21 {
                    // Each goes first in every other round.
                    if round.isMultiple(of: 2) { before.append(try milliseconds { try read(everyTask) }) }
                    after.append(try milliseconds { try read(sql) })
                    if !round.isMultiple(of: 2) { before.append(try milliseconds { try read(everyTask) }) }
                    whole.append(
                        try milliseconds {
                            _ = try SQLiteQueries.spotlightTasks(db, now: Self.now, calendar: Self.calendar)
                        })
                }
                let medians = [before, after, whole].map { String(format: "%.2f", $0.sorted()[$0.count / 2]) }
                print(
                    "Spotlight, \(count) tasks, \(openPercent)% open, median CPU ms of 21:",
                    "\(medians[0]) every task, \(medians[1]) open tasks, \(medians[2]) with decoding")
            }
        }
    }

    // MARK: - Support

    /// The query as the store runs it.
    private static func statement(_ db: Database) throws -> String {
        var statements: [String] = []
        db.trace { event in
            if case let .statement(statement) = event { statements.append(statement.sql) }
        }
        defer { db.trace(options: []) }
        _ = try SQLiteQueries.spotlightTasks(db, now: now, calendar: calendar)
        #expect(statements.count == 1)
        return try #require(statements.first)
    }

    /// The same query left to SQLite, which then walks every task by ID to save the sort.
    private static func readingEveryTask(_ sql: String) -> String {
        #expect(sql.contains(index))
        return sql.replacingOccurrences(of: index, with: "")
    }

    /// Synthetic tasks with scattered IDs, 1% deleted and the rest completed. Every fifth is a
    /// subtask and every tenth has no project; one project is archived, one deleted, one unknown.
    private static func fill(_ queue: DatabaseQueue, count: Int, openPercent: Int) async throws {
        try SQLiteSchema.migrator(deviceID: { "synthetic-device" }).migrate(queue)
        try await queue.write { db in
            try db.execute(
                sql: """
                    WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 39)
                    INSERT INTO projects (id, name, position, deleted_at, archived)
                    SELECT 'project-' || i, 'Synthetic project ' || i, i, CASE i WHEN 1 THEN 1 END, i = 0
                    FROM n WHERE i <> 2
                    """)
            try db.execute(
                sql: """
                    WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i + 1 < ?1),
                    task(i, id, percent) AS (
                        SELECT i, printf('%08x-0000-4000-8000-%012x', i * 40503 % 65536, i), i * 48271 % 65521 % 100
                        FROM n)
                    INSERT INTO tasks (id, title, priority, project_id, parent_id, due_date, completed_at, deleted_at,
                        created_at, position)
                    SELECT id, 'Synthetic task ' || i, 0, CASE WHEN i % 10 <> 9 THEN 'project-' || (i / 7 % 40) END,
                        CASE WHEN i % 5 = 4
                            THEN printf('%08x-0000-4000-8000-%012x', (i - 1) * 40503 % 65536, i - 1) END,
                        CASE WHEN i % 3 = 0 THEN '2026-03-11' END,
                        CASE WHEN percent >= ?2 AND percent < 99 THEN 1 END, CASE WHEN percent = 99 THEN 1 END,
                        i, i % 977
                    FROM task
                    """,
                arguments: [count, openPercent])
        }
    }
}
