import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoSync
import Testing

@testable import OpenTodoFeatures

/// Ways a live-updates stream could stay down, or stay silent, while the app still wants it.
@MainActor
@Suite("Live updates recover from what they did not ask for")
struct LiveUpdatesRecoveryTests {
    let pollSleeper = ManualSleeper()
    let liveSleeper = ManualSleeper()
    let log = TargetLog()
    let server = ScriptedLiveServer()

    private func make() -> (SyncScheduler, LiveUpdates) {
        let scheduler = SyncScheduler(clock: pollSleeper.clock)
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        let live = LiveUpdates(scheduler: scheduler, clock: liveSleeper.clock)
        live.attach(server.source)
        return (scheduler, live)
    }

    private func connect(_ live: LiveUpdates, with event: SyncEvent) async throws {
        try await waitUntil { server.hasOpenConnection }
        server.send(event)
        try await waitUntil { live.isConnected }
    }

    private var wakeUps: [SyncTrigger] {
        log.triggers.filter { if case .pushHint = $0 { true } else { false } }
    }

    @Test("A request the system cancelled counts as a failure: the poll is back at 30 s and the stream reconnects")
    func cancelledBySystem() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await connect(live, with: .ping)
        #expect(scheduler.pollInterval == .seconds(5 * 60))

        server.fail(with: CancellationError())
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        #expect(live.state == .waiting(.seconds(1)))
        #expect(!scheduler.isLiveChannelConnected)
        #expect(scheduler.pollInterval == .seconds(30))

        // Also while it opens.
        server.script([.fail { CancellationError() }])
        liveSleeper.fire()
        try await waitUntil { liveSleeper.pending == [.seconds(2)] }
        liveSleeper.fire()
        try await connect(live, with: .ping)
        #expect(server.opens == 3)
    }

    @Test("Closing the stream is not a failure: nothing waits and nothing opens again")
    func cancelledByApp() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await connect(live, with: .ping)
        live.setEnabled(false)
        try await waitUntil { server.closed == 1 }
        for _ in 0..<1_000 { await Task.yield() }
        #expect(live.state == .off)
        #expect(liveSleeper.pending.isEmpty)
        #expect(server.opens == 1)
        #expect(!scheduler.isLiveChannelConnected)
    }

    @Test("A server restored from a backup counts from a lower cursor: the next connection's events still wake")
    func lowerCursorAfterRestore() async throws {
        let (scheduler, live) = make()
        live.setEnabled(true)
        try await connect(live, with: .ops(cursor: 5_000))
        server.end()
        try await waitUntil { liveSleeper.pending == [.seconds(1)] }
        liveSleeper.fire()

        try await connect(live, with: .ping)
        server.send(.ops(cursor: 4_001))
        server.send(.ops(cursor: 4_001))
        server.send(.ops(cursor: 4_002))
        // Every cursor before this one was read by then.
        server.send(.ops(cursor: 6_000))
        try await waitUntil { wakeUps.last == .pushHint(cursor: 6_000) }
        await scheduler.waitUntilTriggersSent()
        #expect(
            wakeUps == [
                .pushHint(cursor: nil), .pushHint(cursor: nil), .pushHint(cursor: 4_001), .pushHint(cursor: 4_002),
                .pushHint(cursor: 6_000),
            ])
    }

    @Test("A Retry-After too long for a Duration's milliseconds waits 5 min", arguments: [1e16, 1e300, .infinity])
    func hugeRetryAfter(_ seconds: TimeInterval) async throws {
        server.script([
            .fail { SyncEventsBusy(retryAfter: seconds) }, .fail { AppError.rateLimited(retryAfter: seconds) },
        ])
        let (_, live) = make()
        live.setEnabled(true)
        try await waitUntil { liveSleeper.pending == [LiveUpdates.longRetryDelay] }
        liveSleeper.fire()
        try await waitUntil { server.opens == 2 && liveSleeper.pending == [LiveUpdates.longRetryDelay] }
    }
}
