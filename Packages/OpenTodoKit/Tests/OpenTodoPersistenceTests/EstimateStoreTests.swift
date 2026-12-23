import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #68: `estimate_minutes` on every store, and migration v21 with its back-fill from
/// the registers and the outbox.
@Suite("LocalStore: estimate")
struct EstimateStoreTests {
    private static let day = CalendarDay(year: 2026, month: 3, day: 11)

    private static func task(_ minutes: Int?) -> TaskItem {
        TaskItem(
            id: "t", title: "Plan", due: .floating(day, hour: 9), deadline: day.adding(days: 2),
            estimateMinutes: minutes, createdAt: Fixtures.referenceDate)
    }

    @Test("An estimate is stored, changed and cleared, and the lists carry it", arguments: StoreKind.allCases)
    func roundTrip(kind: StoreKind) async throws {
        let store = try kind.make()
        for minutes in [45, 10_080, 1, nil] as [Int?] {
            let task = Self.task(minutes)
            try await store.write { tx in try tx.upsertTask(task) }
            #expect(try await store.task("t") == task)
            let today = try await store.todaySnapshot(now: Fixtures.referenceDate, calendar: Fixtures.referenceCalendar)
            #expect(today.today == [task])
        }
    }

    @Test("Changing another field keeps the estimate", arguments: StoreKind.allCases)
    func otherFields(kind: StoreKind) async throws {
        let store = try kind.make()
        try await store.write { tx in try tx.upsertTask(Self.task(45)) }
        try await store.write { tx in
            var stored = try #require(try tx.task("t"))
            stored.title = "Plan the week"
            stored.due = .allDay(Self.day)
            try tx.upsertTask(stored)
        }
        let stored = try #require(try await store.task("t"))
        #expect(stored.title == "Plan the week" && stored.estimateMinutes == 45)
        #expect(stored.deadline == Self.day.adding(days: 2))
    }

    @Test("A version 20 database is migrated to v21; rows are kept, estimates come from registers and the outbox")
    func migrationV21() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "opentodo-apple:v20-device" }).migrate(queue, upTo: "v20-index")
        // What the server sent (registers) and what still waits to be sent (outbox), newer.
        let registers: [(id: String, value: String)] = [
            ("set", "45"), ("cleared", "null"), ("too-long", "10081"), ("zero", "0"), ("text", #""45""#),
            ("fraction", "30.5"), ("edited", "45"), ("removed", "45"), ("no-row", "45"),
        ]
        let pending: [(id: String, value: String)] = [("edited", "90"), ("removed", "null"), ("only-pending", "20")]
        let rows = Set((registers + pending).map(\.id)).union(["plain"]).subtracting(["no-row"]).sorted()
        try await queue.write { db in
            for id in rows {
                try db.execute(
                    sql: """
                        INSERT INTO tasks (id, title, priority, project_id, created_at, position, deadline, evening)
                        VALUES (?, 'Kept title', 2, NULL, 0, 3, '2026-03-20', 1)
                        """,
                    arguments: [id])
            }
            for register in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES ('task', ?, 'estimate_minutes', ?, 1, 'd')
                        """,
                    arguments: [register.id, Data(register.value.utf8)])
            }
            for op in pending {
                try db.execute(
                    sql: """
                        INSERT INTO pending_ops
                            (id, entity, entity_id, field, value, ts, device, status, attempts, created_at)
                        VALUES (?, 'task', ?, 'estimate_minutes', ?, 2, 'd', 'pending', 0, 0)
                        """,
                    arguments: ["op-\(op.id)", op.id, Data(op.value.utf8)])
            }
        }
        try queue.close()

        let store = try SQLiteLocalStore(fileURL: url)

        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        var estimates: [String: Int] = [:]
        for id in rows {
            let task = try #require(try await store.task(TaskID(id)))
            estimates[id] = task.estimateMinutes
            #expect(task.title == "Kept title" && task.priority == 2 && task.position == 3)
            #expect(task.deadline == CalendarDay(year: 2026, month: 3, day: 20) && task.evening)
        }
        // A value of another type or out of range is no estimate; a waiting change wins.
        #expect(estimates == ["set": 45, "edited": 90, "only-pending": 20])
        // A register without a row creates none; registers and the outbox are untouched.
        #expect(try await store.task("no-row") == nil)
        #expect(
            try await store.write { try $0.fieldRegisters(kind: .task, field: "estimate_minutes") }.count
                == registers.count)
        #expect(try await store.pendingOps(.all, limit: nil).count == pending.count)
    }
}
