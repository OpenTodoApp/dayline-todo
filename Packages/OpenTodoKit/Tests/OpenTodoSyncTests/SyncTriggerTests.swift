import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing

@testable import OpenTodoPersistence
@testable import OpenTodoSync

/// A `sleep` that suspends until the test releases it; cancelling the sleeping task ends
/// it with `CancellationError`, as `Task.sleep` does.
final class ManualSleeper: Sendable {
    private struct Sleeper {
        var duration: TimeInterval
        var continuation: CheckedContinuation<Void, any Error>
    }

    private let sleepers = Mutex<[UUID: Sleeper]>([:])
    private let log = Mutex<[TimeInterval]>([])

    /// Every requested duration, in order.
    var durations: [TimeInterval] { log.withLock { $0 } }
    var waiting: Int { sleepers.withLock { $0.count } }

    func sleep(_ duration: TimeInterval) async throws {
        let id = UUID()
        log.withLock { $0.append(duration) }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let cancelled = sleepers.withLock { sleepers -> Bool in
                    if Task.isCancelled { return true }
                    sleepers[id] = Sleeper(duration: duration, continuation: continuation)
                    return false
                }
                if cancelled { continuation.resume(throwing: CancellationError()) }
            }
        } onCancel: {
            let sleeper = sleepers.withLock { $0.removeValue(forKey: id) }
            sleeper?.continuation.resume(throwing: CancellationError())
        }
    }

    /// Wakes every sleeper.
    func releaseAll() {
        let all = sleepers.withLock { sleepers in
            defer { sleepers = [:] }
            return Array(sleepers.values)
        }
        for sleeper in all { sleeper.continuation.resume() }
    }

    /// Waits (briefly yielding) until `count` sleepers are waiting.
    func waitForSleepers(_ count: Int) async {
        for _ in 0..<10_000 where waiting < count { await Task.yield() }
    }
}

/// A transport that runs `body` for every exchange.
struct ProbeTransport: SyncTransport {
    let body: @Sendable () throws -> SyncResponse

    func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        try body()
    }
}

@Suite("SyncEngine: triggers, retries and status")
struct SyncTriggerTests {
    private func automatic(_ device: Device, _ sleeper: ManualSleeper) -> SyncEngineClock {
        device.clock.engineClock(sleep: { try await sleeper.sleep($0) })
    }

    private var automaticConfiguration: SyncEngineConfiguration {
        SyncEngineConfiguration(automaticSync: true, jitter: { 1 }, timeZone: { TimeZone(identifier: "UTC")! })
    }

    @Test("Local changes are debounced: a burst of edits is sent in one run, 250 ms after the last")
    func debounce() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(server, configuration: automaticConfiguration, clock: automatic(device, sleeper))

        for index in 0..<5 {
            try await device.createTask("t\(index)", title: "Burst \(index)")
            await engine.trigger(.localChange)
            device.clock.advance(by: 0.1)
        }
        #expect(server.requests.isEmpty)
        await sleeper.waitForSleepers(1)
        sleeper.releaseAll()
        await engine.waitUntilIdle()

        #expect(server.requests.count == 1)
        #expect(server.requests.first?.ops.count == 60)
        #expect(!sleeper.durations.isEmpty && sleeper.durations.allSatisfy { $0 == 0.25 })
    }

    @Test("A manual run retires only an edit timer whose upload succeeded", arguments: [false, true])
    func refreshDuringDebounce(offline: Bool) async throws {
        let server = FakeSyncServer()
        if offline { server.update { $0.faults = [.offline] } }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(server, configuration: automaticConfiguration, clock: automatic(device, sleeper))
        try await device.createTask("t", title: "Pending")
        await engine.trigger(.localChange)
        await sleeper.waitForSleepers(1)
        try #require(sleeper.waiting == 1)

        let report = await engine.sync()
        #expect(report.outcome == (offline ? .stopped(.offline) : .completed))
        #expect(sleeper.waiting == (offline ? 1 : 0))
        let requests = server.requests.count
        sleeper.releaseAll()
        await engine.waitUntilIdle()
        #expect(server.requests.count == requests + (offline ? 1 : 0))
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("An edit timer started while a refresh is on the wire outlives that refresh")
    func newerTimer() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let (started, ready) = AsyncStream.makeStream(of: Void.self)
        let (release, proceed) = AsyncStream.makeStream(of: Void.self)
        let transport = HookedTransport(server) { index in
            if index == 0 {
                ready.finish()
                for await _ in release {}
            }
        }
        let engine = device.engine(transport, configuration: automaticConfiguration, clock: automatic(device, sleeper))
        try await device.createTask("t", title: "Pending")
        await engine.trigger(.localChange)
        let run = Task {
            defer { ready.finish() }  // Also release the test if a regression prevents the exchange.
            return await engine.sync()
        }
        defer { proceed.finish() }
        for await _ in started {}
        await engine.trigger(.localChange)
        proceed.finish()
        #expect(await run.value.outcome == .completed)
        await sleeper.waitForSleepers(1)
        try #require(sleeper.waiting == 1)
        sleeper.releaseAll()
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2)
    }

    @Test("A steady stream of edits still syncs within the maximum delay of 2 s")
    func debounceMaximum() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(server, configuration: automaticConfiguration, clock: automatic(device, sleeper))

        await engine.trigger(.localChange)
        device.clock.advance(by: 1.9)
        await engine.trigger(.localChange)
        for _ in 0..<10_000 where sleeper.durations.count < 2 { await Task.yield() }
        // The first debounce asked for 0.25 s; the second only for what is left of 2 s.
        #expect(sleeper.durations.contains { abs($0 - 0.1) < 0.000_1 })
        await sleeper.waitForSleepers(1)
        sleeper.releaseAll()
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)
    }

    @Test("Without automatic sync a local change does not start a run")
    func manualOnly() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        try await device.createTask("t", title: "Manual")
        await engine.trigger(.localChange)
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)
    }

    @Test("launch, foreground, periodic and manual triggers run at once; concurrent requests coalesce")
    func immediateTriggers() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        for trigger in [SyncTrigger.launch, .foreground, .periodic, .manual] {
            await engine.trigger(trigger)
        }
        await engine.waitUntilIdle()
        // The first run starts at once; the three later triggers join one queued run.
        #expect((1...2).contains(server.requests.count))
    }

    @Test("A wake-up for a cursor the device already has is skipped; a newer one runs")
    func pushHint() async throws {
        let server = FakeSyncServer()
        server.write("task", "r", "title", .string("Remote"), ts: 3)
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        let cursor = try await device.store.syncCheckpoint().cursor
        #expect(server.requests.count == 1)

        await engine.trigger(.pushHint(cursor: cursor))
        await engine.waitUntilIdle()
        #expect(server.requests.count == 1)

        server.write("task", "r", "title", .string("Changed"), ts: 4)
        await engine.trigger(.pushHint(cursor: cursor + 1))
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2)
        #expect(try await device.store.task("r")?.title == "Changed")

        // A membership event carries no cursor: always runs.
        await engine.trigger(.pushHint(cursor: nil))
        await engine.waitUntilIdle()
        #expect(server.requests.count == 3)
    }

    @Test("A wake-up still runs when local changes wait to be sent")
    func pushHintWithOutbox() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        await engine.sync()
        try await device.createTask("t", title: "Waiting")
        await engine.trigger(.pushHint(cursor: 0))
        await engine.waitUntilIdle()
        #expect(server.requests.count == 2)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("Offline keeps the ops, reports offline, does not retry on a timer, and runs when the network is back")
    func offline() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.offline] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(server, configuration: automaticConfiguration, clock: automatic(device, sleeper))
        try await device.createTask("t", title: "Offline")

        let report = await engine.sync()

        #expect(report.outcome == .stopped(.offline))
        #expect(engine.currentActivity.isOffline)
        #expect(engine.currentActivity.lastError == .offline)
        #expect(sleeper.waiting == 0, "offline waits for the network, not for a timer")
        #expect(try await device.store.pendingOps(.all, limit: nil).allSatisfy { $0.status == .pending })

        await engine.trigger(.networkAvailable)
        await engine.waitUntilIdle()
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
        #expect(engine.currentActivity == SyncActivity())
    }

    @Test("A timeout is retried with backoff (1 s, then 2 s) and the retry sends the same op IDs")
    func backoff() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.lostResponse, .lostResponse] }
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(server, configuration: automaticConfiguration, clock: automatic(device, sleeper))
        try await device.createTask("t", title: "Retry")

        await engine.sync()
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations == [1])
        sleeper.releaseAll()
        await sleeper.waitForSleepers(1)
        #expect(sleeper.durations == [1, 2])
        sleeper.releaseAll()
        for _ in 0..<1_000 where server.requests.count < 3 { await Task.yield() }
        await engine.waitUntilIdle()

        #expect(server.requests.count == 3)
        #expect(Set(server.requests.map { $0.ops.map(\.id) }).count == 1)
        #expect(server.applied == 12)
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test("A sign-in refusal marks the sent ops failed and reports it; Retry sends them again")
    func unauthorized() async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.refusal(OpenTodoRefusal(statusCode: 401, code: .unauthorized))] }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        try await device.createTask("t", title: "Sign in")

        let report = await engine.sync()

        #expect(report.outcome == .stopped(.unauthorized))
        #expect(engine.currentActivity.lastRefusal == .unauthorized)
        let ops = try await device.store.pendingOps(.all, limit: nil)
        #expect(ops.count == 12)
        #expect(ops.allSatisfy { $0.status == .failed(.unauthorized) })
        #expect(await engine.diagnostics() == [.refusedRequest(statusCode: 401, code: .unauthorized)])

        try await device.store.retryFailedOps()
        await engine.resetFailures()
        #expect(engine.currentActivity.lastError == nil)
        await engine.sync()
        #expect(try await device.store.pendingOps(.all, limit: nil).isEmpty)
    }

    @Test(
        "A token without the sync scope is insufficientScope, reported with its code (#51)",
        arguments: [OpenTodoErrorCode.insufficientScope, .tokenRestricted])
    func insufficientScope(code: OpenTodoErrorCode) async throws {
        let server = FakeSyncServer()
        server.update { $0.faults = [.refusal(OpenTodoRefusal(statusCode: 403, code: code))] }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        try await device.createTask("t", title: "Kept")
        let report = await engine.sync()
        #expect(report.outcome == .stopped(.insufficientScope))
        #expect(engine.currentActivity.lastError == .insufficientScope)
        #expect(engine.currentActivity.lastRefusal == code)
        let ops = try await device.store.pendingOps(.all, limit: nil)
        #expect(ops.count == 12)
        #expect(ops.allSatisfy { $0.status == .failed(.insufficientScope) })
    }

    @Test("A forbidden request without a scope code says nothing against the token (issue #387)")
    func forbiddenRequest() async throws {
        #expect(SyncEngine.appError(for: OpenTodoRefusal(statusCode: 403, code: .forbidden)) == .contract())
        #expect(SyncEngine.appError(for: OpenTodoRefusal(statusCode: 403, code: .sessionRequired)) == .contract())
        #expect(SyncEngine.appError(for: OpenTodoRefusal(statusCode: 401, code: .unauthorized)) == .unauthorized)
        #expect(SyncEngine.appError(for: OpenTodoRefusal(statusCode: 400, code: .badRequest)) == .contract())
        // Only an error that needs a sign-in makes the app ask for one.
        #expect(!AppError.contract().requiresSignIn)

        let server = FakeSyncServer()
        server.update { $0.faults = [.refusal(OpenTodoRefusal(statusCode: 403, code: .forbidden))] }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(server)
        try await device.createTask("t", title: "Kept")
        let report = await engine.sync()
        #expect(report.outcome == .stopped(.contract()))
        #expect(engine.currentActivity.lastError?.requiresSignIn == false)
        #expect(engine.currentActivity.lastRefusal == .forbidden)
        let ops = try await device.store.pendingOps(.all, limit: nil)
        #expect(!ops.isEmpty && ops.allSatisfy { $0.status == .failed(.contract()) }, "Kept as failed, not lost")
    }

    @Test("Credentials that cannot be produced stop the run without an error that asks for a sign-in (issue #387)")
    func credentialsUnavailable() async throws {
        struct KeychainLocked: Error {}
        let device = Device("opentodo-apple:device-a")
        let engine = SyncEngine(
            store: device.store, transport: ProbeTransport { throw KeychainLocked() }, clock: device.clock.engineClock,
            configuration: .tests)
        try await device.createTask("t", title: "Kept")
        let before = try await device.store.pendingOps(.all, limit: nil)
        let report = await engine.sync()
        #expect(report.outcome == .credentialsUnavailable)
        #expect(engine.currentActivity.lastError == nil, "Nothing that reads as a rejected token")
        #expect(!engine.currentActivity.isSyncing)
        let ops = try await device.store.pendingOps(.all, limit: nil)
        #expect(ops.count == before.count)
        #expect(ops.allSatisfy { $0.status == .pending }, "Still queued for the next run")
    }

    @Test("The activity stream reports syncing, then the result")
    func activityStream() async throws {
        let duringExchange = Mutex<SyncActivity?>(nil)
        let engineSlot = Mutex<SyncEngine?>(nil)
        let transport = ProbeTransport {
            duringExchange.withLock { $0 = engineSlot.withLock { $0 }?.currentActivity }
            throw AppError.offline
        }
        let device = Device("opentodo-apple:device-a")
        let engine = device.engine(transport)
        engineSlot.withLock { $0 = engine }
        let stream = engine.activity()
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == SyncActivity())

        await engine.sync()

        #expect(duringExchange.withLock { $0 }?.isSyncing == true)
        #expect(await iterator.next() == SyncActivity(isOffline: true, lastError: .offline))
    }

    @Test("cancelScheduledRuns stops a pending debounce")
    func cancelScheduled() async throws {
        let server = FakeSyncServer()
        let device = Device("opentodo-apple:device-a")
        let sleeper = ManualSleeper()
        let engine = device.engine(server, configuration: automaticConfiguration, clock: automatic(device, sleeper))
        try await device.createTask("t", title: "Signed out")
        await engine.trigger(.localChange)
        await engine.cancelScheduledRuns()
        await engine.waitUntilIdle()
        #expect(server.requests.isEmpty)
    }
}
