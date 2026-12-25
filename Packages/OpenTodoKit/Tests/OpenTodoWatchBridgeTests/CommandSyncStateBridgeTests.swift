import Foundation
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodoWatchBridge

/// The bridge on the Repository's per-command sync state and "completed today" query
/// (issue #75). The end-to-end test against LiveRepository is in
/// OpenTodoRepositoryTests (`LiveWatchBridgeTests`).
@Suite("Bridge: per-command sync state")
struct CommandSyncStateBridgeTests {
    let transport = FakeTransport()

    @Test("Only a confirmed command is synced; unknown and cancelled tell nothing")
    func mapping() {
        #expect(CommandProgress(CommandSyncState.pending) == .pending)
        #expect(CommandProgress(CommandSyncState.sent) == .pending)
        #expect(CommandProgress(CommandSyncState.confirmed) == .synced)
        #expect(CommandProgress(CommandSyncState.failed(.expired)) == .failed(.expired))
        #expect(CommandProgress(CommandSyncState.rejected(reason: "forbidden")) == .rejected(reason: "forbidden"))
        #expect(CommandProgress(CommandSyncState.unknown) == nil)
        #expect(CommandProgress(CommandSyncState.cancelled) == nil)
    }

    func makeRepository() -> FixtureRepository {
        FixtureRepository(tasks: Tasks.all, calendar: Times.calendar, now: { Times.now })
    }

    func makeBridge(_ port: PhoneWatchBridge.Port) -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port, accountKey: fixtureAccountKey, calendar: Times.calendar,
            timing: .immediate, now: { Times.now })
    }

    /// What App/iOS/WatchLink wires for any Repository.
    func port(_ repository: FixtureRepository) -> PhoneWatchBridge.Port {
        PhoneWatchBridge.Port(
            perform: { command, _ in try await repository.perform(command) },
            commandSyncState: { await repository.commandSyncStateSnapshot($0) })
    }

    let complete = WatchCommand.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)

    @Test("Online: received, then synced")
    func online() async {
        let repository = makeRepository()
        await makeBridge(port(repository)).receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("Offline: received only, synced once the repository confirms it")
    func offline() async {
        let repository = makeRepository()
        await repository.setOffline(true)
        let bridge = makeBridge(port(repository))
        await bridge.receive(commandsEnvelope(complete))
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received])
        await repository.setOffline(false)
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .synced])
    }

    @Test("Failing sync: failed; after the fix and Retry: synced")
    func failedThenSynced() async {
        let repository = makeRepository()
        await repository.setFailure(.failingSync(.expired))
        let bridge = makeBridge(port(repository))
        await bridge.receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received, .failed])
        await repository.setFailure(nil)
        await repository.retryFailed()
        await bridge.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received, .failed, .synced])
    }

    @Test("Refused by the server: rejected")
    func rejected() async {
        let repository = makeRepository()
        await repository.setFailure(.rejecting(reason: "forbidden"))
        await makeBridge(port(repository)).receive(commandsEnvelope(complete))
        #expect(transport.stages(of: "cmd-1") == [.received, .rejected])
        #expect(transport.acks().last?.reason == "forbidden")
    }

    @Test("A state the repository cannot read or tell never produces synced")
    func unreadable() async {
        struct ReadFailure: Error {}
        let bridge = makeBridge(
            PhoneWatchBridge.Port(
                perform: { command, _ in command.id }, commandSyncState: { _ in throw ReadFailure() }))
        await bridge.receive(commandsEnvelope(complete))
        await bridge.refreshProgress()
        let unknown = makeBridge(
            PhoneWatchBridge.Port(perform: { command, _ in command.id }, commandSyncState: { _ in .unknown }))
        await unknown.receive(commandsEnvelope(.complete(Tasks.timed.id, id: "cmd-2", issuedAt: Times.now)))
        await unknown.refreshProgress()
        #expect(transport.stages(of: "cmd-1") == [.received])
        #expect(transport.stages(of: "cmd-2") == [.received])
    }
}

@Suite("Bridge: completed today in the snapshot")
struct CompletedTodaySnapshotTests {
    let transport = FakeTransport()
    let port = FakePort()
    let clock = TestClock()

    func makeBridge() -> PhoneWatchBridge {
        PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: port.port, accountKey: fixtureAccountKey, calendar: Times.calendar,
            timing: .immediate, now: clock.closure)
    }

    func completed(_ task: TaskItem, at date: Date = Times.now) -> TaskItem {
        var task = task
        task.completedAt = date
        return task
    }

    @Test("A Today task completed on the iPhone or the Mac stays visible, completed")
    func completedElsewhere() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(TodayBuckets(today: [Tasks.timed]))
        await bridge.completedTodayChanged([completed(Tasks.today), completed(Tasks.overdue, at: Times.at(-60))])
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.map(\.id) == [Tasks.timed.id, Tasks.overdue.id, Tasks.today.id])
        #expect(snapshot.items.map(\.isCompleted) == [false, true, true])
        #expect(snapshot.items.map(\.isOverdue) == [false, true, false])
        #expect(snapshot.items.last?.completedAt == Times.now)
        #expect(snapshot.totalCount == 1)
    }

    @Test("Completions that never were Today rows stay out")
    func notToday() async {
        let bridge = makeBridge()
        await bridge.todayChanged(TodayBuckets(today: [Tasks.timed]))
        await bridge.completedTodayChanged([completed(Tasks.inbox), completed(Tasks.tomorrow)])
        #expect(transport.snapshots.last?.items.map(\.id) == [Tasks.timed.id])
    }

    @Test("An open row wins; a stale list's completions from yesterday drop out")
    func openWinsAndDayChanges() async {
        let bridge = makeBridge()
        await bridge.todayChanged(TodayBuckets(today: [Tasks.today]))
        await bridge.completedTodayChanged([completed(Tasks.today)])
        #expect(transport.snapshots.last?.items.map(\.isCompleted) == [false])
        await bridge.todayChanged(TodayBuckets())
        #expect(transport.snapshots.last?.items.map(\.isCompleted) == [true])
        clock.advance(by: 86_400)
        await bridge.republish()
        #expect(transport.snapshots.last?.items.isEmpty == true)
    }

    @Test("The repository's row replaces the Watch's own copy of the same completion")
    func repositoryWins() async throws {
        let bridge = makeBridge()
        await bridge.todayChanged(Tasks.buckets)
        await bridge.receive(commandsEnvelope(.complete(Tasks.today.id, id: "cmd-1", issuedAt: Times.now)))
        var renamed = completed(Tasks.today)
        renamed.title = "Task today, renamed on the iPhone"
        await bridge.todayChanged(TodayBuckets(overdue: [Tasks.overdue], today: [Tasks.timed]))
        await bridge.completedTodayChanged([renamed])
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.filter(\.isCompleted).map(\.title) == [renamed.title])
    }

    @Test("More completions than fit: the most recent ones, oldest first")
    func mostRecent() async throws {
        let bridge = makeBridge()
        let many = (0..<15).map { index in
            completed(Tasks.task("done-\(index)", due: .allDay(Times.today)), at: Times.at(Double(-index * 60)))
        }
        await bridge.todayChanged(TodayBuckets(today: [Tasks.timed]))
        await bridge.completedTodayChanged(many)
        let snapshot = try #require(transport.snapshots.last)
        let done = snapshot.items.filter(\.isCompleted).map(\.id)
        #expect(done.count == TodaySnapshot.maximumCompletedItemCount)
        #expect(done == many.prefix(TodaySnapshot.maximumCompletedItemCount).reversed().map(\.id))
    }

    @Test("run() follows the repository: a completion made on the iPhone reaches the Watch")
    func runWithRepository() async throws {
        let repository = FixtureRepository(tasks: Tasks.all, calendar: Times.calendar, now: { Times.now })
        let bridge = PhoneWatchBridge(
            transport: transport, storage: InMemoryWatchBridgeStorage(), port: fixturePort(repository), accountKey: fixtureAccountKey,
            calendar: Times.calendar, timing: .immediate, now: { Times.now })
        let running = Task {
            await bridge.run(
                today: repository.todayAhead(days: TodayAhead.sharedDays), completedToday: repository.completedToday(),
                statusChanges: AsyncStream { $0.finish() })
        }
        defer { running.cancel() }
        try await repository.perform(.complete(Tasks.today, at: Times.now))
        for _ in 0..<500 where transport.snapshots.last?.items.contains(where: \.isCompleted) != true {
            try await Task.sleep(for: .milliseconds(10))
        }
        let snapshot = try #require(transport.snapshots.last)
        #expect(snapshot.items.first { $0.id == Tasks.today.id }?.isCompleted == true)
    }
}
