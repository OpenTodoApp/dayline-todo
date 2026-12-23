import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

struct ReminderSnapshotStoreTests {
    @Test("A migrated sparse account reads only reminder dependencies once per committed revision")
    func sparseReads() async throws {
        let reads = Mutex(0)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.trace { event in
                guard case let .statement(statement) = event, statement.sql.hasPrefix("SELECT"),
                    ["FROM reminders", "FROM tasks", "FROM projects", "FROM places"].contains(
                        where: statement.sql.contains)
                else { return }
                reads.withLock { $0 += 1 }
            }
        }
        let db = try DatabaseQueue(configuration: configuration)
        try SQLiteSchema.migrator(deviceID: { "fixture" }).migrate(db, upTo: "v12")
        let now = Fixtures.referenceDate
        let tasks = Fixtures.largeTaskList(count: 500).tasks
        let parked = TaskItem(id: "parked", title: "Parked", start: .someday, createdAt: now)
        let linked = TaskItem(
            id: "linked", title: "Linked", location: TaskLocation(name: "Cached place", placeID: "linked-place"),
            projectID: "child",
            createdAt: now)
        let fire = now.addingTimeInterval(60)
        let absolute = Reminder(id: "absolute", taskID: parked.id, kind: .absolute, fireAt: fire)
        let arrive = Reminder(id: "arrive", taskID: linked.id, kind: .arrive, radiusMeters: 150)
        try await db.write { db in
            let transaction = SQLiteTransaction(db: db, faultInjector: nil)
            // Project rows as a version 12 database holds them: `projects.archived` came
            // with v18 (issue #418), so today's `upsertProject` does not fit this schema.
            func insertProject(_ id: String, _ name: String, parent: String? = nil) throws {
                try db.execute(
                    sql: "INSERT INTO projects (id, name, position, parent_id) VALUES (?, ?, 0, ?)",
                    arguments: [id, name, parent])
            }
            try OlderSchema.write(db) { older in
                for task in tasks + [parked, linked] { try older.upsertTask(task) }
            }
            for index in 0..<200 {
                try insertProject("project-\(index)", "Synthetic project")
            }
            try insertProject("child", "Child", parent: "root")
            try insertProject("root", "Root")
            try transaction.upsertPlace(
                Place(
                    id: "linked-place", name: "Synthetic linked place",
                    geo: .coordinate(Coordinate(latitude: 0.02, longitude: 0.03))))
            try transaction.upsertPlace(Place(id: "unused-place", name: "Unused"))
            for index in 0..<200 {
                try transaction.upsertReminder(
                    Reminder(
                        id: ReminderID("deleted-\(index)"), taskID: .init("unused"), kind: .absolute,
                        fireAt: fire, deletedAt: now))
            }
            try transaction.upsertReminder(absolute)
            try transaction.upsertReminder(arrive)
        }
        let store = try SQLiteLocalStore(writer: db, faultInjector: nil)
        let plan = try await db.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN SELECT * FROM reminders WHERE deleted_at IS NULL")
                .map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("reminders_scheduling") })

        reads.withLock { $0 = 0 }
        async let first = store.reminderSnapshot()
        async let second = store.reminderSnapshot()
        let (snapshot, shared) = try await (first, second)
        #expect(snapshot == shared)
        #expect(snapshot.tasks.map(\.id) == ["linked", "parked"])
        #expect(snapshot.reminders.map(\.id) == ["absolute", "arrive"])
        #expect(snapshot.projects.map(\.id) == ["child", "root"])
        #expect(snapshot.places.map(\.id) == ["linked-place"])
        #expect(reads.withLock { $0 } == 6)

        let revision = store.reminderRevision
        let checkpoint = try await store.syncCheckpoint()
        try await store.write { try $0.setSyncCheckpoint(checkpoint) }
        #expect(store.reminderRevision == revision)
        #expect(try await store.reminderSnapshot() == snapshot)
        #expect(reads.withLock { $0 } == 6)

        await #expect(throws: CancellationError.self) {
            try await store.write { transaction in
                try transaction.setProjectDeletedAt("root", now)
                throw CancellationError()
            }
        }
        #expect(store.reminderRevision == revision)
        #expect(try await store.reminderSnapshot() == snapshot)

        try await store.write { transaction in
            try transaction.setProjectDeletedAt("root", now)
            try transaction.removePlace("linked-place")
        }
        #expect(store.reminderRevision == revision + 1)
        let changed = try await store.reminderSnapshot()
        #expect(changed.projects.map(\.id) == ["child"])
        #expect(changed.places.isEmpty)
        #expect(reads.withLock { $0 } == 12)
    }
}
