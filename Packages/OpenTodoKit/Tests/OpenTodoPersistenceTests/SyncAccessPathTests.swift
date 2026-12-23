import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

struct SyncAccessPathTests {
    @Test("An unanalyzed store seeks both register lookup keys")
    func registerLookupPlan() throws {
        let queue = try DatabaseQueue()
        _ = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        try queue.read { db in
            var sql = ""
            db.trace { event in
                if case let .statement(statement) = event { sql = statement.expandedSQL }
            }
            _ = try SQLiteTransaction(db: db, faultInjector: nil).fieldRegisters(kind: .task, field: "series_id")
            db.trace(options: [])
            let plan = try Self.plan(db, sql)
            #expect(plan.contains { $0.contains("SEARCH") && $0.contains("entity=? AND field=?") }, "\(plan)")
        }
    }

    @Test("Migrated label lookups seek the membership index and keep the original visibility rules")
    func labelLookupPlanAndMigration() async throws {
        let queue = try DatabaseQueue()
        try SQLiteSchema.migrator(deviceID: { "synthetic-device" }).migrate(queue, upTo: "v12")
        let now = Fixtures.referenceDate
        try await queue.write { db in
            try OlderSchema.write(db) { tx in
                try tx.upsertLabel(TaskLabel(id: "rare", name: "Synthetic"))
                try tx.upsertLabel(TaskLabel(id: "other", name: "Synthetic other", deletedAt: now))
                try tx.upsertTask(TaskItem(
                    id: "match", title: "Synthetic task", labelIDs: ["rare", "rare", "other"], createdAt: now))
                try tx.upsertTask(TaskItem(id: "parent", title: "Synthetic parent", completedAt: now, createdAt: now))
                try tx.upsertTask(TaskItem(
                    id: "kept", title: "Synthetic child", labelIDs: ["rare"], parentID: "parent", createdAt: now))
                try tx.upsertTask(TaskItem(
                    id: "done", title: "Synthetic completion", labelIDs: ["rare"], completedAt: now, createdAt: now))
                try tx.upsertTask(TaskItem(
                    id: "deleted", title: "Synthetic deleted", labelIDs: ["rare"], deletedAt: now, createdAt: now))
            }
        }
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        // The open subtask of a completed parent is listed like any open task (issue #408).
        #expect(try await Set(store.labelTasksSnapshot("rare").map(\.id)) == ["match", "kept"])
        #expect(try await store.labelTasksSnapshot("other").isEmpty)
        let before = try await store.write { try $0.tasks(carryingLabel: "rare") }
        #expect(Set(before.map(\.id)) == ["match", "kept", "done"])

        try await queue.read { db in
            var sql = ""
            db.trace { event in
                if case let .statement(statement) = event, statement.sql.contains("t.title, t.notes") {
                    sql = statement.expandedSQL
                }
            }
            _ = try SQLiteQueries.labelTasks(db, labelID: "rare")
            db.trace(options: [])
            let plan = try Self.plan(db, sql)
            #expect(plan.contains { $0.contains("SEARCH") && $0.contains("label_id=?") }, "\(plan)")
            #expect(!plan.contains { $0.contains("json_each") || $0.hasPrefix("SCAN t ") }, "\(plan)")
        }

        var edited = try #require(try await store.task("match"))
        edited.labelIDs = ["other"]
        try await store.write { [edited] in try $0.upsertTask(edited) }
        #expect(try await store.labelTasksSnapshot("rare").map(\.id) == ["kept"])
        try await store.applyServerChanges(ServerChanges(purged: [.task("match")], cursor: 1))
        #expect(try await store.write { try $0.tasks(carryingLabel: "other").isEmpty })
        let purgedMemberships = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM task_label_membership WHERE task_id = 'match'")
        }
        #expect(purgedMemberships == 0)
    }

    @Test("A migrated FTS index skips unrelated upserts and tracks text changes")
    func guardedFTSUpdate() async throws {
        let queue = try DatabaseQueue()
        try SQLiteSchema.migrator(deviceID: { "synthetic-device" }).migrate(queue, upTo: "v12")
        let task = TaskItem(
            id: "synthetic", title: "Synthetic orchid", notes: String(repeating: "synthetic cactus ", count: 250),
            createdAt: Fixtures.referenceDate)
        try await queue.write { try OlderSchema.write($0) { try $0.upsertTask(task) } }
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)

        var edited = task
        edited.priority = 2
        let changes = try await queue.write { [edited] db in
            let before = db.totalChangesCount
            try SQLiteTransaction(db: db, faultInjector: nil).upsertTask(edited)
            return db.totalChangesCount - before
        }
        #expect(changes == 1, "Only the task row should change")
        #expect(try await store.searchSnapshot("cactus").map(\.id) == [task.id])

        edited.notes = "Synthetic rose"
        try await store.write { [edited] in try $0.upsertTask(edited) }
        #expect(try await store.searchSnapshot("cactus").isEmpty)
        #expect(try await store.searchSnapshot("rose").map(\.id) == [task.id])
        edited.title = "Synthetic dahlia"
        edited.notes = nil
        try await store.write { [edited] in try $0.upsertTask(edited) }
        #expect(try await store.searchSnapshot("orchid").isEmpty)
        #expect(try await store.searchSnapshot("rose").isEmpty)
        #expect(try await store.searchSnapshot("dahlia").map(\.id) == [task.id])
    }

    private static func plan(_ db: Database, _ sql: String) throws -> [String] {
        try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }
    }
}
