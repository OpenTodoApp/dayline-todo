import Foundation
import GRDB
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// Issue #28: an upgrade keeps the edits that were not sent yet, their op IDs, the device ID
/// and the cursor, and after a restart the server stores every edit exactly once.
///
/// The App Store and direct Mac 1.0.0 tags both end at v19. Keep the v17 and v18
/// fixtures for older installations. Each fixture uses the frozen migrations and
/// fictional rows in the SQL format of that version, without opening a user database.
@Suite("Upgrade: queued edits, op IDs and cursor survive and sync exactly once (issue #28)")
struct UpgradePendingEditsTests {
    static let sourceSchemas = ["v17", "v18", "v19"]

    /// One queued op of the synthetic account, as the outbox table holds it.
    struct QueuedOp: Sendable {
        var id: String
        var command: String?
        var task: String
        var field: String
        var text: String
        var ts: Int64

        /// What must not change: ID, command, entity, field, value, clock, device, order.
        func fact(device: String, sequence: Int64) -> String {
            "\(id)|\(command ?? "-")|task|\(task)|\(field)|\"\(text)\"|\(ts)|\(device)|\(sequence)"
        }
    }

    static let device = "opentodo-apple:synthetic-device"
    /// The fixture has pulled the first two entries of the server's log.
    static let cursor: Int64 = 2

    /// An edit of a synced task (one command, two fields) and a task captured offline.
    /// `field` is the op-schema name: a task's note is `description` there (``TaskField``)
    /// and `notes` only in the local row.
    static let queued = [
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000001", command: "command-rename", task: "task-seeds",
            field: "title", text: "Order tomato seeds", ts: 1_765_000_000_001),
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000002", command: "command-rename", task: "task-seeds",
            field: "description", text: "Ask at the market", ts: 1_765_000_000_002),
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000003", command: "command-capture", task: "task-hose",
            field: "title", text: "Fix the hose", ts: 1_765_000_000_003),
        QueuedOp(
            id: "0a000000-0000-4000-8000-000000000004", command: nil, task: "task-hose", field: "description",
            text: "Behind the shed", ts: 1_765_000_000_004),
    ]

    static var facts: [String] {
        queued.enumerated().map { index, op in op.fact(device: device, sequence: Int64(index) + 1) }
    }

    /// A server another device wrote to: a project, a task this device has (log entries 1
    /// and 2) and a task it has not pulled yet (entries 3 and 4).
    static func makeServer() -> FakeSyncServer {
        let server = FakeSyncServer()
        server.write("project", "project-garden", "name", .string("Garden"), ts: 10)
        server.write("task", "task-seeds", "title", .string("Order seeds"), ts: 11)
        server.write("task", "task-fence", "title", .string("Paint the fence"), ts: 12)
        server.write("task", "task-fence", "description", .string("Two coats"), ts: 13)
        return server
    }

    /// A database file of schema `version` with rows, registers, outbox, cursor and device
    /// ID of the synthetic account.
    static func makeFixture(schema version: String) async throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenTodoSyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("store.sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { device }).migrate(queue, upTo: version)
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO projects (id, name, position) VALUES ('project-garden', 'Garden', 1)")
            try db.execute(
                sql: """
                    INSERT INTO tasks (id, title, notes, priority, created_at, position) VALUES
                        ('task-seeds', 'Order tomato seeds', 'Ask at the market', 4, 1765000000000, 1),
                        ('task-hose', 'Fix the hose', 'Behind the shed', 4, 1765000000000, 2)
                    """)
            let registers = [
                ("project", "project-garden", "name", #""Garden""#, Int64(10)),
                ("task", "task-seeds", "title", #""Order seeds""#, Int64(11)),
            ]
            for (entity, id, field, value, ts) in registers {
                try db.execute(
                    sql: """
                        INSERT INTO field_registers (entity, entity_id, field, value, ts, device)
                        VALUES (?, ?, ?, ?, ?, 'web-device')
                        """,
                    arguments: [entity, id, field, Data(value.utf8), ts])
            }
            for op in queued {
                try db.execute(
                    sql: """
                        INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device,
                            status, attempts, created_at)
                        VALUES (?, ?, 'task', ?, ?, ?, ?, ?, 'pending', 0, 1765000000000)
                        """,
                    arguments: [op.id, op.command, op.task, op.field, Data("\"\(op.text)\"".utf8), op.ts, device])
            }
            try db.execute(
                sql: "UPDATE sync_state SET cursor = ?, generation = 'generation-1' WHERE singleton = 1",
                arguments: [cursor])
            // The first copy was complete: later requests do not ask for `latest_docs`.
            try db.execute(
                sql: "INSERT INTO sync_meta (key, value) VALUES ('first_copy_complete', ?), ('backfill_ack', ?)",
                arguments: [Data("true".utf8), Data("0".utf8)])
        }
        try queue.close()
        return url
    }

    /// The outbox as ``QueuedOp/fact(device:sequence:)`` lines, in outbox order.
    static func outbox(_ store: SQLiteLocalStore) async throws -> [String] {
        try await store.pendingOps(.all, limit: nil).map { op in
            let command = op.commandID?.rawValue ?? "-"
            let value = String(decoding: op.value, as: UTF8.self)
            return "\(op.id.rawValue)|\(command)|\(op.entity.kind.rawValue)|\(op.entity.id)|\(op.field)|\(value)"
                + "|\(op.ts)|\(op.device)|\(op.sequence)"
        }
    }

    /// One launch: opens the file (migrating it when needed) and syncs once with a new engine.
    static func launch(
        _ url: URL, _ server: FakeSyncServer
    ) async throws -> (store: SQLiteLocalStore, report: SyncRunReport) {
        let store = try SQLiteLocalStore(fileURL: url)
        let engine = SyncEngine(
            store: store, transport: server, clock: TestClock().engineClock, configuration: .tests)
        return (store, await engine.sync())
    }

    @Test("Opening the older database migrates it and changes nothing in the outbox", arguments: sourceSchemas)
    func upgradeKeepsOutbox(schema: String) async throws {
        let url = try await Self.makeFixture(schema: schema)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        for _ in 0..<2 {
            // The first pass upgrades; the second is the next launch.
            let store = try SQLiteLocalStore(fileURL: url)
            #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
            #expect(try await Self.outbox(store) == Self.facts)
            #expect(try await store.pendingOps(.all, limit: nil).map(\.attempts) == [0, 0, 0, 0])
            let checkpoint = try await store.syncCheckpoint()
            #expect(checkpoint.deviceID == Self.device)
            #expect(checkpoint.cursor == Self.cursor)
            #expect(checkpoint.generation == "generation-1")
            #expect(try await store.task("task-seeds")?.title == "Order tomato seeds")
            #expect(try await store.task("task-hose")?.notes == "Behind the shed")
        }
    }

    @Test("A damaged row is rebuilt from the registers and the queue without stopping sync", arguments: sourceSchemas)
    func damagedRowIsRebuilt(schema: String) async throws {
        let url = try await Self.makeFixture(schema: schema)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]', deadline = 'never' WHERE id = 'task-seeds'")
        }
        try queue.close()
        let server = Self.makeServer()

        let (store, report) = try await Self.launch(url, server)
        #expect(report.outcome == .completed)
        #expect(server.applied == Self.queued.count, "The queued edits were sent")
        let task = try #require(try await store.task("task-seeds"))
        #expect(task.title == "Order tomato seeds", "The newer, queued title")
        #expect(task.labelIDs.isEmpty && task.deadline == nil)
        #expect(try await store.task("task-fence")?.title == "Paint the fence", "The rest of the exchange too")
        #expect(try await store.fieldRegisters().contains { $0.entity == .task("task-seeds") && $0.field == "title" })
    }

    @Test(
        "After the upgrade and a restart the queued edits reach the server exactly once",
        arguments: sourceSchemas)
    func syncsExactlyOnce(schema: String) async throws {
        let url = try await Self.makeFixture(schema: schema)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let server = Self.makeServer()
        let ids = Self.queued.map(\.id)

        // Launch 1 (the upgrade): the server stores the edits, the answer is lost.
        server.update { $0.faults = [.lostResponse] }
        let first = try await Self.launch(url, server)
        #expect(first.report.outcome != .completed)
        #expect(first.report.opsAcknowledged == 0)
        #expect(server.applied == ids.count)
        #expect(try await Self.outbox(first.store) == Self.facts, "Unconfirmed edits stay queued, unchanged")
        #expect(try await first.store.syncCheckpoint().cursor == Self.cursor)

        // Launch 2 (restart): the same IDs from the same device and cursor; nothing twice.
        let second = try await Self.launch(url, server)
        #expect(second.report.outcome == .completed)
        #expect(server.requests.count == 2)
        for request in server.requests {
            #expect(request.device == Self.device)
            #expect(request.cursor == Self.cursor)
            #expect(request.ops.map(\.id).sorted() == ids)
            #expect(Set(request.ops.map(\.device)) == [Self.device])
            #expect(request.features?.contains("latest_docs") != true, "An upgrade is not a first copy")
        }
        #expect(server.applied == ids.count)
        #expect(server.backup().duplicates == ids.count)
        #expect(try await second.store.pendingOps(.all, limit: nil).isEmpty)
        let checkpoint = try await second.store.syncCheckpoint()
        #expect(checkpoint.cursor == server.latestSeq)
        #expect(checkpoint.deviceID == Self.device)
        #expect(checkpoint.generation == "generation-1")

        // Launch 3: nothing is left to send.
        let third = try await Self.launch(url, server)
        #expect(third.report.outcome == .completed)
        #expect(server.requests.last?.ops.isEmpty == true)
        #expect(server.requests.last?.cursor == server.latestSeq)
        #expect(server.applied == ids.count)
        #expect(server.backup().duplicates == ids.count)

        // The server's log holds each edit once, and both sides show the same tasks.
        let logged = server.backup().log.compactMap { entry -> String? in
            guard case let .op(op) = entry else { return nil }
            return op.id
        }
        for id in ids {
            #expect(logged.filter { $0 == id }.count == 1)
        }
        #expect(server.values("task", "task-seeds")["title"] == .string("Order tomato seeds"))
        #expect(server.values("task", "task-seeds")["description"] == .string("Ask at the market"))
        #expect(server.values("task", "task-hose")["title"] == .string("Fix the hose"))
        #expect(server.values("task", "task-hose")["description"] == .string("Behind the shed"))
        let seeds = try await third.store.task("task-seeds")
        #expect(seeds?.title == "Order tomato seeds")
        #expect(seeds?.notes == "Ask at the market")
        let hose = try await third.store.task("task-hose")
        #expect(hose?.title == "Fix the hose")
        #expect(hose?.notes == "Behind the shed")
        // What another device wrote in the meantime arrived as well.
        let fence = try await third.store.task("task-fence")
        #expect(fence?.title == "Paint the fence")
        #expect(fence?.notes == "Two coats")
    }
}
