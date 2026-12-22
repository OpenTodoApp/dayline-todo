import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// The outbox counts SQLite works out must be those of the decoded ops
/// (``SQLiteQueries/decodedOutboxSummary(_:)``).
@Suite("Outbox summary query")
struct OutboxSummaryQueryTests {
    private static let now = Fixtures.referenceDate

    /// A migrated database that also accepts a status this version does not know.
    private static func makeStore() async throws -> (store: SQLiteLocalStore, queue: DatabaseQueue) {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil, retryDelay: { _ in .milliseconds(5) })
        try await queue.write { try $0.execute(sql: "PRAGMA ignore_check_constraints = ON") }
        return (store, queue)
    }

    private static func insert(
        _ db: Database, id: any DatabaseValueConvertible, command: (any DatabaseValueConvertible)?,
        status: any DatabaseValueConvertible = "pending", detail: String? = nil
    ) throws {
        try db.execute(
            sql: """
                INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device,
                    status, status_detail, created_at)
                VALUES (?, ?, 'task', 'synthetic', 'title', x'2222', 1, 'synthetic-device', ?, ?, 1)
                """,
            arguments: [id, command, status, detail])
    }

    /// `count` ops, three to a command and every 50th without one: every 20th failed, every
    /// 30th refused, unless `allPending`.
    private static func fill(_ db: Database, count: Int, allPending: Bool = false) throws {
        try db.execute(
            sql: """
                WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i + 1 < ?1)
                INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device,
                    status, status_detail, created_at)
                SELECT printf('%08x-0000-4000-8000-%012x', (i * 40503) % 65536, i),
                    CASE WHEN i % 50 <> 0
                        THEN printf('%08x-0000-4000-9000-%012x', (i / 3 * 40503) % 65536, i / 3) END,
                    'task', 'synthetic', 'title', x'2222', i, 'synthetic-device',
                    CASE WHEN ?2 THEN 'pending' WHEN i % 20 = 1 THEN 'failed' WHEN i % 30 = 2 THEN 'rejected'
                        ELSE 'pending' END,
                    CASE WHEN NOT ?2 AND i % 20 = 1 THEN ?3 END, i
                FROM n
                """,
            arguments: [count, allPending, String(decoding: JSONEncoder().encode(AppError.offline), as: UTF8.self)])
    }

    /// The SQL statements `body` runs.
    private static func statements(_ db: Database, _ body: () throws -> Void) throws -> [String] {
        var statements: [String] = []
        db.trace { event in
            if case let .statement(statement) = event { statements.append(statement.sql) }
        }
        defer { db.trace(options: []) }
        try body()
        return statements
    }

    // MARK: Counts

    @Test("Any mix of commands, single ops and statuses is counted as the decoded ops are")
    func matchesDecodedOps() async throws {
        let (_, queue) = try await Self.makeStore()
        try await queue.write { db in
            let statuses = ["pending", "failed", "rejected"]
            // A command named like an op, both spellings of é, the Kelvin sign (equal to K), a NUL and blobs.
            let regular: [(any DatabaseValueConvertible)?] = [nil, nil, "a", "b", "A", "", "0", "o:0"]
            let irregular: [(any DatabaseValueConvertible)?] = [
                "\u{E9}", "e\u{301}", "\u{212A}", "K", "x\0\u{E9}", "x\0e\u{301}", Data("a".utf8), Data(),
            ]
            // A linear congruential generator, so every run sees the same queues.
            var seed: UInt64 = 61
            func random(_ bound: Int) -> Int {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return Int((seed >> 33) % UInt64(bound))
            }
            for round in 0..<400 {
                try db.execute(sql: "DELETE FROM pending_ops")
                let commands = round.isMultiple(of: 2) ? regular : regular + irregular
                for index in 0..<random(14) {
                    try Self.insert(
                        db, id: "\(index)", command: commands[random(commands.count)], status: statuses[random(3)])
                }
                #expect(
                    try SQLiteQueries.outboxSummary(db) == SQLiteQueries.decodedOutboxSummary(db), "round \(round)")
            }
        }
    }

    @Test("IDs that Swift holds equal count once, also when SQLite does not")
    func equalIDs() async throws {
        let (_, queue) = try await Self.makeStore()
        try await queue.write { db in
            try Self.insert(db, id: "1", command: "caf\u{E9}")
            try Self.insert(db, id: "2", command: "cafe\u{301}")
            try Self.insert(db, id: "3", command: "plain")
            try Self.insert(db, id: "4", command: Data("plain".utf8), status: "failed")
            #expect(
                try SQLiteQueries.outboxSummary(db)
                    == OutboxSummary(pendingChangeCount: 2, failedChangeCount: 1, sendableOpCount: 3))

            // The same for ops without a command, and for bytes that are not UTF-8.
            try db.execute(sql: "DELETE FROM pending_ops")
            try Self.insert(db, id: "\u{E9}", command: nil)
            try Self.insert(db, id: "e\u{301}", command: nil)
            #expect(try SQLiteQueries.outboxSummary(db) == OutboxSummary(pendingChangeCount: 1, sendableOpCount: 2))
            try db.execute(
                sql: """
                    UPDATE pending_ops SET command_id = CASE id WHEN 'e\u{301}' THEN CAST(x'80' AS TEXT)
                        ELSE CAST(x'81' AS TEXT) END
                    """)
            #expect(try SQLiteQueries.outboxSummary(db) == OutboxSummary(pendingChangeCount: 1, sendableOpCount: 2))
        }
    }

    @Test("A long queue is counted without reading its ops, through every status change")
    func largeQueue() async throws {
        let (store, queue) = try await Self.makeStore()
        try await store.applyServerChanges(ServerChanges(cursor: 1, syncedAt: Self.now))
        try await queue.write { try Self.fill($0, count: 10_000, allPending: true) }

        func summary() async throws -> OutboxSummary {
            try await queue.read { db in
                let expected = try SQLiteQueries.decodedOutboxSummary(db)
                let statements = try Self.statements(db) {
                    let actual = try SQLiteQueries.outboxSummary(db)
                    #expect(actual == expected)
                }
                #expect(statements.count == 2 && statements.first == SQLiteQueries.outboxCounts, "\(statements)")
                return expected
            }
        }
        // 3,334 commands of up to three ops, and 200 ops of their own.
        #expect(
            try await summary()
                == OutboxSummary(pendingChangeCount: 3_534, sendableOpCount: 10_000, lastSyncedAt: Self.now))

        let ops = try await store.pendingOps(.sendable, limit: nil).map(\.id)
        try await store.markOpsFailed(Array(ops[..<1_000]), error: .offline)
        let failed = try await summary()
        #expect(failed.pendingChangeCount == 3_534 && failed.sendableOpCount == 9_000)
        #expect(failed.failedChangeCount == 354)

        // Refused as a whole, these commands are no longer waiting.
        try await store.markOpsRejected(ops[1_002..<1_602].map { OpRejection(opID: $0, reason: "forbidden") })
        let refused = try await summary()
        #expect(refused.rejectedChangeCount == 212 && refused.pendingChangeCount == 3_322)
        #expect(refused.failedChangeCount == 354 && refused.sendableOpCount == 8_400)

        try await store.retryFailedOps()
        try await store.acknowledgeOps(Array(ops[..<999]))
        let sent = try await summary()
        #expect(sent.failedChangeCount == 0 && sent.sendableOpCount == 8_401)
        #expect(sent.pendingChangeCount == 2_969 && sent.rejectedChangeCount == 212)
    }

    // MARK: Values that cannot be read

    @Test("An unknown status fails as before, naming the first one in outbox order")
    func unknownStatus() async throws {
        let (store, queue) = try await Self.makeStore()
        try await queue.write { db in
            try Self.insert(db, id: "1", command: "a")
            try Self.insert(db, id: "2", command: "a", status: "sent")
            try Self.insert(db, id: "3", command: nil, status: "gone")
        }
        await #expect(throws: LocalStoreError.corruptValue("pending_ops.status sent")) {
            try await store.outboxSummary()
        }
        // The status is reported before a missing checkpoint.
        try await queue.write { try $0.execute(sql: "DELETE FROM sync_state") }
        await #expect(throws: LocalStoreError.corruptValue("pending_ops.status sent")) {
            try await store.outboxSummary()
        }
        try await queue.write { try $0.execute(sql: "DELETE FROM pending_ops") }
        await #expect(throws: LocalStoreError.corruptValue("sync_state is empty")) {
            try await store.outboxSummary()
        }
    }

    @Test("A failure or refusal without a readable reason still counts; a status stored as a blob is read")
    func unreadableDetail() async throws {
        let (store, queue) = try await Self.makeStore()
        try await queue.write { db in
            try Self.insert(db, id: "1", command: "a", status: "failed", detail: "{")
            try Self.insert(db, id: "2", command: "b", status: "failed")
            try Self.insert(db, id: "3", command: "c", status: "rejected")
        }
        let counts = OutboxSummary(pendingChangeCount: 2, failedChangeCount: 2, rejectedChangeCount: 1)
        #expect(try await store.outboxSummary() == counts)
        try await queue.write { try $0.execute(sql: "UPDATE pending_ops SET status = CAST(status AS BLOB)") }
        #expect(try await store.outboxSummary() == counts)
    }

    // MARK: Observation

    @Test("The query observes the columns it counts and finds commands in their index")
    func observedColumnsAndPlan() async throws {
        let (_, queue) = try await Self.makeStore()
        try await queue.read { db in
            let region = try db.makeStatement(sql: SQLiteQueries.outboxCounts).databaseRegion
            #expect(region.description == "pending_ops(command_id,id,status)")
            let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + SQLiteQueries.outboxCounts)
                .map { $0["detail"] as String }
            #expect(plan.contains { $0.contains("COVERING INDEX pending_ops_by_command") }, "\(plan)")
        }
    }

    @Test("An observer follows the status changes and an unreadable status until it is repaired")
    func observation() async throws {
        let (store, queue) = try await Self.makeStore()
        let outbox = Received(store.observeOutbox())
        #expect(await outbox.received { $0 == OutboxSummary() })
        let op = LocalOp(entity: .task("t1"), field: "title", value: json("\"Synthetic\""))
        try await store.applyLocalChange(LocalChange(commandID: "c1", ops: [op], now: Self.now))
        #expect(await outbox.received { $0 == OutboxSummary(pendingChangeCount: 1, sendableOpCount: 1) })
        try await store.markOpsFailed([op.id], error: .offline)
        #expect(await outbox.received { $0 == OutboxSummary(pendingChangeCount: 1, failedChangeCount: 1) })

        try await queue.write { try $0.execute(sql: "UPDATE pending_ops SET status = 'sent'") }
        #expect(await value(from: store.observeDataHealth()) { $0.isReadFailing } != nil)
        #expect(outbox.values.count == 3, "The last counts stay; nothing is sent")
        try await queue.write { try $0.execute(sql: "UPDATE pending_ops SET status = 'rejected'") }
        #expect(await outbox.received { $0 == OutboxSummary(rejectedChangeCount: 1) })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
        #expect(outbox.values.count == 4)
    }

    // MARK: Measurement

    @Test(
        "Time of the counts against decoding every op",
        .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_OUTBOX_TIMING"] == "1"))
    func timing() async throws {
        for (count, allPending) in [(10, true), (1_000, true), (10_000, true), (10_000, false)] {
            let (_, queue) = try await Self.makeStore()
            try await queue.write { db in
                try Self.fill(db, count: count, allPending: allPending)
                func fastest(_ body: () throws -> OutboxSummary) throws -> Duration {
                    try (0..<20).map { _ in try ContinuousClock().measure { _ = try body() } }.min() ?? .zero
                }
                let decoded = try fastest { try SQLiteQueries.decodedOutboxSummary(db) }
                let counted = try fastest { try SQLiteQueries.outboxSummary(db) }
                print("Outbox summary, \(count) ops, all pending \(allPending): \(decoded) decoded, \(counted) counted")
            }
        }
    }
}
