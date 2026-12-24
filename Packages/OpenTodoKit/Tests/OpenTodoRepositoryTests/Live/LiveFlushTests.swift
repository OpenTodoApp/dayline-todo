import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync
import Testing
@testable import OpenTodoRepository

@Suite("LiveRepository: outbox flush")
struct LiveFlushTests {
    @Test("Flush pushes the outbox through /api/v1/sync and acknowledges it", arguments: StoreKind.allCases)
    func flush(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let (id, commandID) = try await h.create("Buy oat milk")
        let opIDs = try await h.store.pendingOps(.command(commandID), limit: nil).map(\.id.rawValue)

        await h.repository.flush()

        let call = try #require(h.server.syncCalls.first)
        #expect(h.server.syncCalls.count == 1)
        #expect(call.ops.map(\.id) == opIDs)
        // One protocol exchange pushes and pulls (WP-30): no push-only request any more.
        #expect(!call.features.contains("push_only"))
        #expect(call.features.contains("clock_skew"))
        #expect(call.features.contains("invalid_ops"))
        #expect(call.cursor == 0)
        #expect(call.device == (try await h.store.syncCheckpoint().deviceID))
        // Timestamps travel as integers, never in exponent notation.
        #expect(!call.rawBody.contains("e+"))
        #expect(h.server.task(id)?["title"] == .string("Buy oat milk"))
        #expect(h.server.task(id)?["created_at"] == .number(1_773_223_200_000))

        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(id)?.syncState == .synced)
        let status = try await h.repository.statusSnapshot()
        #expect(status.pendingChangeCount == 0)
        #expect(status.lastSyncedAt == Fixtures.referenceDate)
        #expect(status.lastError == nil)
        // Acknowledged values are the registers a later sync re-sends after a restore.
        #expect(try await h.store.fieldRegisters().count == opIDs.count)
    }

    @Test("A lost response is retried with the same op IDs and creates no duplicates", arguments: StoreKind.allCases)
    func lostResponse(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.update { $0.dropSyncResponses = 1 }
        let (id, _) = try await h.create("Call the plumber")
        let opCount = try await h.outbox().count

        await h.repository.flush()

        // The client does not repeat a request with changes (issue #81): the next run sends it.
        #expect(h.server.syncCalls.count == 1)
        #expect(try await h.outbox().count == opCount)
        #expect(try await h.task(id)?.syncState == .notSynced)

        await h.repository.flush()

        let calls = h.server.syncCalls
        #expect(calls.count == 2)
        #expect(calls[0].ops.map(\.id) == calls[1].ops.map(\.id))
        #expect(h.server.taskIDs == [id.rawValue])
        #expect(h.server.appliedOpCount == opCount)
        #expect(try await h.outbox().isEmpty)
        #expect(try await h.task(id)?.syncState == .synced)
    }

    @Test("Ops whose answers were lost on every attempt stay queued and are resent later without duplicates")
    func lostResponsesUntilNextFlush() async throws {
        let h = try await Harness(retry: RetryPolicy(maximumAttempts: 2))
        h.server.update { $0.dropSyncResponses = 2 }
        let (id, commandID) = try await h.create("Renew passport")

        await h.repository.flush()
        #expect(h.server.syncCalls.count == 1, "One request for each run")
        await h.repository.flush()

        // Applied on the server, but the device never heard back: still pending, input kept.
        #expect(h.server.syncCalls.count == 2)
        let pending = try await h.store.pendingOps(.command(commandID), limit: nil)
        #expect(pending.count == 12)
        #expect(pending.allSatisfy { $0.status == .pending && $0.attempts == 2 })
        #expect(try await h.task(id)?.syncState == .notSynced)
        var status = try await h.repository.statusSnapshot()
        #expect(status.lastError == .timeout(cfRay: nil))
        #expect(status.isOffline)
        #expect(status.pendingChangeCount == 1)

        await h.repository.flush()

        #expect(h.server.syncCalls.count == 3)
        #expect(h.server.syncCalls[2].ops.map(\.id) == pending.map(\.id.rawValue))
        #expect(h.server.taskIDs == [id.rawValue])
        #expect(h.server.appliedOpCount == 12)
        #expect(try await h.outbox().isEmpty)
        status = try await h.repository.statusSnapshot()
        #expect(status.lastError == nil)
        #expect(!status.isOffline)
    }

    @Test("Offline keeps every change; back online they are sent in outbox order", arguments: StoreKind.allCases)
    func offlineThenOnline(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.update { $0.network = .offline }
        let (id, _) = try await h.create("Draft")
        let created = try #require(try await h.task(id))
        try await h.repository.perform(.complete(created, at: h.clock.now))
        let completed = try #require(try await h.task(id))
        var renamed = completed
        renamed.title = "Final"
        try await h.repository.perform(try #require(Command.update(completed, to: renamed)))
        let queued = try await h.outbox()

        await h.repository.flush()

        #expect(h.server.taskIDs.isEmpty)
        let stored = try #require(try await h.task(id))
        #expect(stored.title == "Final")
        #expect(stored.isCompleted)
        #expect(stored.syncState == .notSynced)
        #expect(try await h.outbox().map(\.id) == queued.map(\.id))
        var status = try await h.repository.statusSnapshot()
        #expect(status.isOffline)
        #expect(status.lastError == .offline)
        #expect(status.pendingChangeCount == 3)
        #expect(status.failedChangeCount == 0)

        h.server.update { $0.network = .up }
        await h.repository.flush()

        let sent = h.server.syncCalls.flatMap(\.ops).map(\.id)
        #expect(sent == queued.map(\.id.rawValue))
        #expect(h.server.task(id)?["title"] == .string("Final"))
        #expect(h.server.task(id)?["completed_at"] == .number(1_773_223_200_000))
        #expect(try await h.outbox().isEmpty)
        status = try await h.repository.statusSnapshot()
        #expect(!status.isOffline)
        #expect(status.lastError == nil)
    }

    @Test("A sign-in failure marks the changes failed, keeps the input, and Retry sends them")
    func failureKeepsInput() async throws {
        let h = try await Harness()
        h.server.update { $0.network = .accessGate }
        let (id, _) = try await h.create("Expense report")

        await h.repository.flush()

        let stored = try #require(try await h.task(id))
        #expect(stored.title == "Expense report")
        guard case let .failed(error) = stored.syncState else {
            Issue.record("expected failed, got \(stored.syncState)")
            return
        }
        #expect(error.requiresSignIn)
        var status = try await h.repository.statusSnapshot()
        #expect(status.failedChangeCount == 1)
        #expect(status.pendingChangeCount == 1)
        #expect(status.lastError?.requiresSignIn == true)
        #expect(!status.isOffline)

        // Failed changes wait for Retry; a plain flush does not resend them.
        h.server.update { $0.network = .up }
        await h.repository.flush()
        #expect(h.server.syncCalls.isEmpty)

        await h.repository.retryFailed()
        #expect(h.server.task(id)?["title"] == .string("Expense report"))
        #expect(try await h.task(id)?.syncState == .synced)
        status = try await h.repository.statusSnapshot()
        #expect(status.failedChangeCount == 0)
        #expect(status.lastError == nil)
    }

    @Test(
        "A refused op shows rejected with the server's value; the input stays available",
        arguments: StoreKind.allCases)
    func refusedOp(kind: StoreKind) async throws {
        let original = TaskItem(id: "shared-task", title: "Server title", createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        h.server.update { state in
            state.refuse = { $0.field == "title" ? "forbidden" : nil }
        }
        var edited = original
        edited.title = "My title"
        edited.priority = 1
        try await h.repository.perform(try #require(Command.update(original, to: edited)))

        await h.repository.flush()

        let stored = try #require(try await h.task("shared-task"))
        #expect(stored.syncState == .rejected(reason: "forbidden"))
        #expect(stored.title == "Server title")
        #expect(stored.priority == 1)
        #expect(h.server.task("shared-task")?["priority"] == .number(1))
        #expect(h.server.task("shared-task")?["title"] == .string("Server title"))

        let rejected = try await h.repository.rejectedChanges()
        #expect(rejected.count == 1)
        #expect(rejected.first?.reason == "forbidden")
        #expect(rejected.first?.fields == ["title"])
        #expect(rejected.first?.current.title == "Server title")
        #expect(rejected.first?.attempted.title == "My title")

        // Refused ops are never sent again.
        await h.repository.flush()
        #expect(h.server.syncCalls.count == 1)

        try await h.repository.discardRejectedChanges(of: "shared-task")
        #expect(try await h.task("shared-task")?.syncState == .synced)
        #expect(try await h.repository.rejectedChanges().isEmpty)
    }

    @Test(
        "The unsent-change count (sign-out, account switch) adds refused changes, each change once (#154)",
        arguments: StoreKind.allCases)
    func unsentChangeCount(kind: StoreKind) async throws {
        let original = TaskItem(id: "shared-task", title: "Server title", createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        h.server.update { state in
            state.refuse = { $0.field == "title" ? "forbidden" : nil }
        }
        #expect(try await h.repository.unsentChangeCount() == 0)
        var edited = original
        edited.title = "My title"
        edited.priority = 1
        try await h.repository.perform(try #require(Command.update(original, to: edited)))
        #expect(try await h.repository.unsentChangeCount() == 1, "Two ops of one command count once")

        await h.repository.flush()
        #expect(try await h.repository.rejectedChanges().count == 1)
        #expect(try await h.repository.statusSnapshot().pendingChangeCount == 0)
        #expect(try await h.repository.unsentChangeCount() == 1, "The refused title is still only on this device")

        h.server.update { $0.network = .offline }
        _ = try await h.create("Written offline")
        #expect(try await h.repository.statusSnapshot().pendingChangeCount == 1)
        #expect(try await h.repository.unsentChangeCount() == 2)

        try await h.repository.discardRejectedChanges(of: "shared-task")
        #expect(try await h.repository.unsentChangeCount() == 1)
    }

    @Test("A refused create the server does not have keeps the local row visible")
    func refusedCreate() async throws {
        let h = try await Harness()
        h.server.update { state in state.refuse = { _ in "not_in_scope" } }
        let (id, _) = try await h.create("Shared shopping")

        await h.repository.flush()

        let stored = try #require(try await h.task(id))
        #expect(stored.title == "Shared shopping")
        #expect(stored.syncState == .rejected(reason: "not_in_scope"))
        #expect(try await h.repository.rejectedChanges().first?.fields.count == 12)
    }

    @Test("unknown_field is kept as failed, rate_limited stays pending")
    func temporaryRefusals() async throws {
        let h = try await Harness()
        h.server.update { state in
            state.refuse = { op in
                switch op.field {
                case "labels": "unknown_field"
                default: nil
                }
            }
        }
        let (id, commandID) = try await h.create("Labels")
        await h.repository.flush()
        let ops = try await h.store.pendingOps(.command(commandID), limit: nil)
        #expect(ops.map(\.field) == ["labels"])
        #expect(ops.first?.status.isFailed == true)
        #expect(try await h.task(id)?.syncState == .failed(.contract()))

        h.server.update { state in state.refuse = { _ in "rate_limited" } }
        let (_, second) = try await h.create("Later")
        await h.repository.flush()
        #expect(try await h.store.pendingOps(.command(second), limit: nil).allSatisfy { $0.status == .pending })
        #expect(try await h.repository.statusSnapshot().lastError == .rateLimited(retryAfter: nil))
    }

    @Test("Automatic sync sends after a command without being asked")
    func autoSync() async throws {
        let h = try await Harness(autoSync: true)
        let (id, _) = try await h.create("Automatic")
        await h.repository.waitUntilIdle()
        #expect(h.server.task(id)?["title"] == .string("Automatic"))
        #expect(try await h.outbox().isEmpty)
    }

    @Test("Batches keep each entity's ops together and stay in outbox order")
    func batching() {
        func op(_ entity: String, _ sequence: Int64) -> PendingOp {
            PendingOp(
                id: OpID("op-\(sequence)"), entity: .task(TaskID(entity)), field: "title", value: Data("1".utf8),
                ts: 1, device: "d", sequence: sequence, createdAt: Fixtures.referenceDate)
        }
        let ops = [op("a", 1), op("b", 2), op("a", 3), op("c", 4), op("b", 5)]
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 3).map(\.sequence) == [1, 3])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 4).map(\.sequence) == [1, 2, 3, 5])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 1).map(\.sequence) == [1, 3])
        #expect(OutboxBatchPlanner.nextBatch(ops, limit: 500).count == 5)
        #expect(OutboxBatchPlanner.nextBatch([], limit: 500).isEmpty)
    }

    @Test("The device clock adopts the server's time when it is more than 2 s off")
    func clockOffset() async throws {
        let h = try await Harness()
        h.server.update { $0.serverTime = 1_773_223_200_000 + 60_000 }
        try await h.create("Skewed")
        await h.repository.flush()
        #expect(try await h.store.syncCheckpoint().clock.offset == 60_000)
    }

    @Test("A changed server generation re-sends what the old one had confirmed")
    func generationChange() async throws {
        let h = try await Harness()
        let (id, _) = try await h.create("Before restore")
        await h.repository.flush()
        #expect(try await h.store.syncCheckpoint().generation == "generation-1")

        // The server was restored from a backup that does not have the task.
        h.server.restoreEmptyBackup(generation: "generation-2")
        let (second, _) = try await h.create("After restore")
        await h.repository.flush()
        await h.repository.flush()

        #expect(try await h.store.syncCheckpoint().generation == "generation-2")
        #expect(h.server.task(id)?["title"] == .string("Before restore"))
        #expect(h.server.task(second)?["title"] == .string("After restore"))
        #expect(try await h.outbox().isEmpty)
    }
}
