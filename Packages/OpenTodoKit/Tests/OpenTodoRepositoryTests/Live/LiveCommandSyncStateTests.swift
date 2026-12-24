import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoWatchBridge
import Synchronization
import Testing
@testable import OpenTodoRepository

/// Per-command sync state and "completed today" on LiveRepository (issue #75), against the
/// fake server, and the Watch bridge on top of it.
@Suite("LiveRepository: command sync state")
struct LiveCommandSyncStateTests {
    @Test(
        "Pending, sent while unanswered, confirmed only once the server acknowledged it",
        arguments: StoreKind.allCases)
    func pendingSentConfirmed(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        #expect(try await h.repository.commandSyncStateSnapshot("never-performed") == .unknown)
        h.server.update { $0.network = .offline }
        let (_, commandID) = try await h.create("Water the plants")
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .pending)

        // Not even the server's version could be read (issue #31): nothing was handed over.
        await h.repository.flush()
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .pending)

        // The server stores it, but the answer is lost: still only sent.
        h.server.update { state in
            state.network = .up
            state.dropSyncResponses = 10
        }
        await h.repository.flush()
        #expect(h.server.appliedOpCount > 0)
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .sent)

        h.server.update { $0.dropSyncResponses = 0 }
        await h.repository.flush()
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .confirmed)
    }

    @Test("A change waits to be sent until the server confirmed it", arguments: StoreKind.allCases)
    func hasChangesToSend(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        #expect(await h.repository.hasChangesToSend() == false)
        h.server.update { $0.network = .offline }
        _ = try await h.create("Water the plants")
        #expect(await h.repository.hasChangesToSend())
        h.server.update { $0.network = .up }
        await h.repository.flush()
        #expect(await h.repository.hasChangesToSend() == false)
    }

    @Test("The stream starts with the current state and ends at confirmed", arguments: StoreKind.allCases)
    func stream(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.update { $0.network = .offline }
        let (_, commandID) = try await h.create("Book flights")
        let states = h.repository.commandSyncState(commandID)
        #expect(await firstValue(from: states) == .pending)
        h.server.update { $0.network = .up }
        await h.repository.flush()
        #expect(await firstValue(from: states) { $0 == .confirmed } == .confirmed)
    }

    @Test("A failed send is failed until Retry, then confirmed", arguments: StoreKind.allCases)
    func failedThenRetried(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.update { $0.network = .accessGate }
        let (_, commandID) = try await h.create("Expense report")
        await h.repository.flush()
        guard case let .failed(error) = try await h.repository.commandSyncStateSnapshot(commandID) else {
            Issue.record("expected failed")
            return
        }
        #expect(error.requiresSignIn)

        // Retry while the server is still unreachable: sent again, then failed again.
        await h.repository.retryFailed()
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) != .confirmed)

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .confirmed)
    }

    @Test(
        "An op the server refuses makes the command rejected, also after the user discards the refusal",
        arguments: StoreKind.allCases)
    func rejected(kind: StoreKind) async throws {
        let original = TaskItem(id: "shared-task", title: "Server title", createdAt: Fixtures.referenceDate)
        let h = try await Harness(kind, tasks: [original])
        h.server.seed(original)
        h.server.update { state in state.refuse = { $0.field == "title" ? "forbidden" : nil } }
        var edited = original
        edited.title = "My title"
        edited.priority = 1
        let commandID = try await h.repository.perform(try #require(Command.update(original, to: edited)))

        await h.repository.flush()

        // The priority op was stored, the title op refused: the command is not confirmed.
        #expect(h.server.task("shared-task")?["priority"] == .number(1))
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .rejected(reason: "forbidden"))
        try await h.repository.discardRejectedChanges(of: "shared-task")
        #expect(try await h.repository.commandSyncStateSnapshot(commandID) == .rejected(reason: "forbidden"))
    }

    @Test("Undone before it was sent: cancelled, and the undo has nothing to send", arguments: StoreKind.allCases)
    func undoneBeforeSending(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        let (id, _) = try await h.create("Draft")
        await h.repository.flush()
        let task = try #require(try await h.task(id))
        let complete = try await h.repository.perform(.complete(task, at: h.clock.now))
        let undo = try await h.repository.undo(complete)
        #expect(try await h.repository.commandSyncStateSnapshot(complete) == .cancelled)
        #expect(try await h.repository.commandSyncStateSnapshot(undo) == .confirmed)
        #expect(h.server.syncCalls.count == 1)
    }

    @Test("A repository opened later on the same store still answers", arguments: StoreKind.allCases)
    func afterRestart(kind: StoreKind) async throws {
        let h = try await Harness(kind)
        h.server.update { $0.network = .offline }
        let (_, confirmed) = try await h.create("Confirmed later")
        h.server.update { $0.network = .up }
        await h.repository.flush()
        h.server.update { $0.network = .offline }
        let (_, waiting) = try await h.create("Still waiting")

        let restarted = LiveRepository(
            store: h.store, client: h.client, clock: h.clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }), dayChanges: .never)
        #expect(try await restarted.commandSyncStateSnapshot(confirmed) == .confirmed)
        #expect(try await restarted.commandSyncStateSnapshot(waiting) == .pending)
        h.server.update { $0.network = .up }
        await restarted.flush()
        #expect(try await restarted.commandSyncStateSnapshot(waiting) == .confirmed)
    }
}

@Suite("LiveRepository: completed today")
struct LiveCompletedTodayTests {
    @Test("Completions of today, most recent first, until the day changes", arguments: StoreKind.allCases)
    func completedToday(kind: StoreKind) async throws {
        let days = ManualDayChanges()
        let h = try await Harness(kind, dayChanges: days.signal)
        let (first, _) = try await h.create("First")
        let (second, _) = try await h.create("Second")
        let stream = h.repository.completedToday()
        #expect(await firstValue(from: stream) == [])

        try await h.repository.perform(.complete(try #require(try await h.task(first)), at: h.clock.now))
        h.clock.advance(by: 60)
        try await h.repository.perform(.complete(try #require(try await h.task(second)), at: h.clock.now))
        let completed = await firstValue(from: stream) { $0.count == 2 }
        #expect(completed?.map(\.id) == [second, first])

        // The next day, without any write.
        h.clock.advance(by: 86_400)
        days.fire()
        #expect(await firstValue(from: stream) { $0.isEmpty } == [])
    }
}

/// What the bridge hands to WatchConnectivity: only the queued acks matter here.
final class AckRecorder: WatchTransport {
    private let sent = Mutex<[WatchEnvelope]>([])

    var isReachable: Bool { false }
    func updateLatest(_ envelope: WatchEnvelope) -> WatchHandoff { .accepted }
    func transfer(_ envelope: WatchEnvelope) { sent.withLock { $0.append(envelope) } }
    func sendNow(_ envelope: WatchEnvelope) {}

    func stages(of id: CommandID) -> [Ack.Stage] {
        sent.withLock { $0 }.compactMap { envelope in
            if case let .ack(ack) = envelope.decode(), ack.id == id { return ack.stage }
            return nil
        }
    }
}

/// The issue's "Done when": with LiveRepository the Watch shows "Synced" only after the
/// server acknowledged the op.
@Suite("Watch bridge on LiveRepository")
struct LiveWatchBridgeTests {
    let task = TaskItem(
        id: "task-watch", title: "Task on the Watch", due: .allDay(CalendarDay(year: 2026, month: 3, day: 11)),
        createdAt: Fixtures.referenceDate.addingTimeInterval(-86_400))

    func bridge(_ h: Harness, transport: AckRecorder) -> PhoneWatchBridge {
        let repository = h.repository
        return PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(),
            port: PhoneWatchBridge.Port(
                perform: { command, shown in
                    try await repository.performFromWatch(command, for: shown)
                    return command.id
                },
                commandSyncState: { try await repository.commandSyncStateSnapshot($0) }),
            accountKey: "fixture-account", calendar: Fixtures.referenceCalendar, timing: .immediate, now: { Fixtures.referenceDate })
    }

    func complete(_ id: CommandID) throws -> WatchEnvelope {
        try WatchEnvelope.commands([.complete(task.id, id: id, issuedAt: Fixtures.referenceDate, accountKey: "fixture-account")])
    }

    @Test("Received at once; synced only after the server's acknowledgement", arguments: StoreKind.allCases)
    func syncedOnlyAfterAck(kind: StoreKind) async throws {
        let h = try await Harness(kind, tasks: [task])
        let transport = AckRecorder()
        let bridge = bridge(h, transport: transport)
        h.server.update { $0.network = .offline }

        await bridge.receive(try complete("cmd-1"))
        #expect(transport.stages(of: "cmd-1") == [.received])

        // Sent, but no answer (offline, then a lost answer): still "Sent to iPhone".
        await h.repository.flush()
        await bridge.refreshProgress()
        h.server.update { state in
            state.network = .up
            state.dropSyncResponses = 10
        }
        await h.repository.flush()
        await bridge.refreshProgress()
        #expect(h.server.appliedOpCount > 0)
        #expect(transport.stages(of: "cmd-1") == [.received])

        h.server.update { $0.dropSyncResponses = 0 }
        await h.repository.flush()
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("Failed, then synced after Retry; refused for good: rejected", arguments: StoreKind.allCases)
    func failedAndRejected(kind: StoreKind) async throws {
        let h = try await Harness(kind, tasks: [task])
        let transport = AckRecorder()
        let bridge = bridge(h, transport: transport)
        h.server.update { $0.network = .accessGate }
        await bridge.receive(try complete("cmd-1"))
        await h.repository.flush()
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .failed])

        h.server.update { $0.network = .up }
        await h.repository.retryFailed()
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .failed, .synced])

        h.server.update { state in state.refuse = { _ in "forbidden" } }
        await bridge.receive(
            try WatchEnvelope.commands([.uncomplete(task.id, id: "cmd-2", issuedAt: Fixtures.referenceDate, accountKey: "fixture-account")]))
        await h.repository.flush()
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-2") == [.received, .rejected])
    }

    @Test("Live wiring: status changes drive the acks without asking", arguments: StoreKind.allCases)
    func runLoop(kind: StoreKind) async throws {
        let h = try await Harness(kind, tasks: [task])
        let transport = AckRecorder()
        let bridge = bridge(h, transport: transport)
        let repository = h.repository
        // As App/iOS/WatchLink wires it: a tick for every status update.
        let statuses = repository.status()
        let ticks = AsyncStream<Void> { continuation in
            let forward = Task {
                for await _ in statuses { continuation.yield() }
                continuation.finish()
            }
            continuation.onTermination = { _ in forward.cancel() }
        }
        let running = Task {
            await bridge.run(
                today: repository.todayAhead(days: TodayAhead.sharedDays), completedToday: repository.completedToday(), statusChanges: ticks)
        }
        defer { running.cancel() }

        await bridge.receive(try complete("cmd-1"))
        await h.repository.flush()
        for _ in 0..<500 where transport.stages(of: "cmd-1").count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }
}
