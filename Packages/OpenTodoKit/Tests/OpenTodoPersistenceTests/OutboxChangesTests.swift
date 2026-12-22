import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// The signal for readers of something else than the outbox counts
/// (``SQLiteLocalStore/outboxChanges()``, issue #61). It is sent before the commit's write
/// returns, so a stream without one by then gets none from that commit.
@Suite("Changes of the outbox without its counts", .timeLimit(.minutes(1)))
struct OutboxChangesTests {
    private static let now = Fixtures.referenceDate
    private static let op = LocalOp(entity: .task("task"), field: "title", value: json("\"Synthetic\""))

    /// - Parameter pooled: A `DatabasePool` on a file, as for an ordinary account, or a
    ///   `DatabaseQueue`, as for an encrypted one.
    /// - Returns: The store, and how often its connections counted the outbox so far.
    private static func makeStore(pooled: Bool) throws -> (store: SQLiteLocalStore, counted: @Sendable () -> Int) {
        let log = Log()
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            db.trace { event in
                guard case let .statement(statement) = event, statement.sql == SQLiteQueries.outboxCounts else {
                    return
                }
                log.counted.withLock { $0 += 1 }
            }
        }
        let writer: any DatabaseWriter =
            pooled
            ? try DatabasePool(path: TemporaryDatabase.makeURL().path, configuration: configuration)
            : try DatabaseQueue(configuration: configuration)
        return (try SQLiteLocalStore(writer: writer, faultInjector: nil), { log.counted.withLock { $0 } })
    }

    private final class Log: Sendable {
        let counted = Mutex(0)
    }

    private static func isSignalled(_ changes: AsyncStream<Void>, within timeout: Duration) async -> Bool {
        await value(from: changes, timeout: timeout) != nil
    }

    @Test(
        "An op that takes the place of another reaches every listener, though the counts stay equal",
        arguments: [false, true])
    func equalCounts(pooled: Bool) async throws {
        let (store, counted) = try Self.makeStore(pooled: pooled)
        try await store.applyLocalChange(LocalChange(commandID: "first", ops: [Self.op], now: Self.now))
        let counts = try await store.outboxSummary()
        #expect(counted() == 1, "The trace sees the query")

        let listeners = [store.outboxChanges(), store.outboxChanges()]
        let other = LocalOp(entity: .task("other"), field: "title", value: json("\"Synthetic\""))
        try await store.applyLocalChange(
            LocalChange(commandID: "second", ops: [other], cancelling: "first", now: Self.now))
        for changes in listeners { #expect(await Self.isSignalled(changes, within: .seconds(5))) }
        #expect(counted() == 1, "Nothing is counted for a signal")
        #expect(try await store.outboxSummary() == counts)
    }

    @Test(
        "Each change of an op and each stored exchange is signalled; an attempt to send is not",
        arguments: [false, true])
    func signalledCommits(pooled: Bool) async throws {
        let (store, counted) = try Self.makeStore(pooled: pooled)
        let (now, op) = (Self.now, Self.op)
        let steps: [(String, isSignalled: Bool, @Sendable (SQLiteLocalStore) async throws -> Void)] = [
            (
                "a task", false,
                { store in
                    try await store.write {
                        try $0.upsertTask(TaskItem(id: "task", title: "Synthetic", createdAt: now))
                    }
                }
            ),
            ("an op", true, { _ = try await $0.applyLocalChange(LocalChange(ops: [op], now: now)) }),
            ("the op handed to the network", false, { try await $0.markOpsSent([op.id]) }),
            ("the op handed to the network again", false, { try await $0.markOpsSent([op.id]) }),
            ("the op failed", true, { try await $0.markOpsFailed([op.id], error: .offline) }),
            ("the op waiting again", true, { try await $0.retryFailedOps() }),
            (
                "a corrected timestamp", true,
                { store in
                    try await store.write { try $0.setTimestamp(9, ofOps: [op.id]) }
                }
            ),
            (
                "a refusal rolled back", false,
                { store in
                    await #expect(throws: SimulatedCrash.self) {
                        try await store.write { tx -> Void in
                            try tx.markOpsRejected([OpRejection(opID: op.id, reason: "forbidden")])
                            throw SimulatedCrash(step: .serverAcksApplied)
                        }
                    }
                }
            ),
            ("the op confirmed", true, { try await $0.acknowledgeOps([op.id]) }),
            (
                "an exchange that changed no op", true,
                { store in
                    try await store.applyServerChanges(ServerChanges(cursor: 1, syncedAt: now))
                }
            ),
            ("the user's retry of failed reads", true, { $0.retryFailedReads() }),
        ]
        for (name, isSignalled, change) in steps {
            let changes = store.outboxChanges()
            try await change(store)
            let isReceived = await Self.isSignalled(changes, within: isSignalled ? .seconds(5) : .milliseconds(50))
            #expect(isReceived == isSignalled, "\(name)")
        }
        #expect(counted() == 0)
    }

    @Test("Once the database is closed the stream stays open and sends nothing")
    func closing() async throws {
        let (store, _) = try Self.makeStore(pooled: true)
        let received = Received(store.outboxChanges())
        try await store.applyLocalChange(LocalChange(ops: [Self.op], now: Self.now))
        #expect(await received.received { true })
        try store.closeForUpgrade()

        let changes = store.outboxChanges()
        let ended = Mutex(false)
        let reader = Task {
            for await _ in changes { Issue.record("A closed database changed") }
            ended.withLock { $0 = true }
        }
        await #expect(throws: (any Error).self) { try await store.markOpsFailed([Self.op.id], error: .offline) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!ended.withLock { $0 })
        #expect(received.values.count == 1)
        reader.cancel()
        await reader.value
    }
}
