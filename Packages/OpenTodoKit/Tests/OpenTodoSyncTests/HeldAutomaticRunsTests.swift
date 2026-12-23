import Foundation
import OpenTodoAPI
import OpenTodoModel
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// While the user reviews changes that block an encrypted upload (issue #81), an exchange
/// would withdraw what they are looking at: ``SyncEngine/setAutomaticRunsHeld(_:)`` keeps
/// back whatever the user did not ask for. Every order is driven by the test, nothing sleeps.
@Suite("SyncEngine: automatic runs wait while they are held", .timeLimit(.minutes(1)))
struct HeldAutomaticRunsTests {
    private let server = FakeSyncServer()
    private let device = Device("opentodo-apple:device-a")
    private let sleeper = ManualSleeper()

    /// An engine with its own timers (the edit timer, retries), which the test fires.
    private func automaticEngine() -> SyncEngine {
        let sleeper = sleeper
        return device.engine(
            server,
            configuration: SyncEngineConfiguration(
                automaticSync: true, jitter: { 1 }, timeZone: { TimeZone(identifier: "UTC")! }),
            clock: device.clock.engineClock(sleep: { try await sleeper.sleep($0) }))
    }

    @Test(
        "No trigger of the app starts a run while held; one run follows for all of them",
        arguments: [
            SyncTrigger.launch, .foreground, .periodic, .networkAvailable, .pushHint(cursor: nil),
            .pushHint(cursor: 99),
        ])
    func triggers(_ trigger: SyncTrigger) async throws {
        let engine = device.engine(server)
        await engine.setAutomaticRunsHeld(true)
        for _ in 0..<3 {
            await engine.trigger(trigger)
            await engine.waitUntilIdle()
        }
        #expect(server.requests.isEmpty)
        #expect(!engine.currentActivity.isSyncing)

        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
    }

    @Test("Ending a hold that kept nothing back starts nothing")
    func nothingWaited() async {
        let engine = device.engine(server)
        await engine.setAutomaticRunsHeld(true)
        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)
    }

    @Test("A change made meanwhile, in another window or by Siri, is sent after the hold")
    func localChange() async throws {
        let engine = automaticEngine()
        await engine.setAutomaticRunsHeld(true)
        try await device.createTask("t", title: "Made during the review")
        await engine.trigger(.localChange)
        await sleeper.waitForSleepers(1)
        sleeper.releaseAll()
        await engine.waitUntilIdle()
        #expect(await engine.sync(manual: false).outcome == .skipped)
        #expect(server.requests.isEmpty)
        #expect(try await device.store.pendingOps(.all, limit: nil).allSatisfy { $0.status == .pending })

        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A retry that comes due meanwhile runs after the hold")
    func retry() async throws {
        server.update { $0.faults = [.failure(.rateLimited(retryAfter: 120))] }
        let engine = automaticEngine()
        try await device.createTask("t", title: "Refused for a while")
        await engine.sync()
        await sleeper.waitForSleepers(1)

        await engine.setAutomaticRunsHeld(true)
        device.clock.advance(by: 121)
        sleeper.releaseAll()
        for _ in 0..<1_000 { await Task.yield() }
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)

        await engine.setAutomaticRunsHeld(false)
        for _ in 0..<10_000 where server.requests.isEmpty { await Task.yield() }
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("The user's own sync runs while held and covers what was kept back before it")
    func ownSync() async throws {
        let engine = device.engine(server)
        await engine.setAutomaticRunsHeld(true)
        await engine.trigger(.periodic)
        await engine.waitUntilIdle()
        #expect(await engine.sync().outcome == .completed)
        #expect(server.requests.count == 1)

        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
    }

    @Test("Holding stops an automatic run on its way, which starts over afterwards")
    func runOnItsWay() async throws {
        let gate = WireGate(server, holding: [0])
        let engine = device.engine(gate)
        await engine.trigger(.periodic)
        await gate.waitUntilOnWire(0)
        await engine.setAutomaticRunsHeld(true)
        await engine.waitUntilIdle()
        #expect(gate.cancelled == [0])
        #expect(server.requests.isEmpty)

        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
    }

    @Test("Holding does not stop the user's own sync on its way; what comes behind it waits")
    func ownSyncOnItsWay() async throws {
        let gate = WireGate(server, holding: [0])
        let engine = device.engine(gate)
        let own = Task { await engine.sync() }
        await gate.waitUntilOnWire(0)
        await engine.setAutomaticRunsHeld(true)
        await engine.trigger(.periodic)
        gate.release(0)
        #expect(await own.value.outcome == .completed)
        await engine.waitUntilIdle()
        #expect(gate.cancelled.isEmpty)
        #expect(server.requests.count == 1)

        await engine.setAutomaticRunsHeld(false)
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2)
    }
}
