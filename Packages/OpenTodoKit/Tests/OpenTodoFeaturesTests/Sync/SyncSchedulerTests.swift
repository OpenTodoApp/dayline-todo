import Foundation
import OpenTodoSync
import Synchronization
import Testing
@testable import OpenTodoFeatures

/// A sleep that returns only when the test fires it; cancelling it throws.
final class ManualSleeper: Sendable {
    private struct State {
        var pending: [UUID: (duration: Duration, continuation: CheckedContinuation<Void, any Error>)] = [:]
        var cancelled: Set<UUID> = []
    }

    private let state = Mutex(State())
    private let time = Mutex(Date(timeIntervalSince1970: 1_800_000_000))

    /// Moves the clock's time on; no sleep ends by it.
    func advance(by seconds: TimeInterval) {
        time.withLock { $0 += seconds }
    }

    var clock: SyncSchedulerClock {
        var clock = SyncSchedulerClock { [self] duration in
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    let isCancelled = state.withLock { state in
                        if state.cancelled.contains(id) { return true }
                        state.pending[id] = (duration, continuation)
                        return false
                    }
                    if isCancelled { continuation.resume(throwing: CancellationError()) }
                }
            } onCancel: {
                let continuation = state.withLock { state in
                    state.cancelled.insert(id)
                    return state.pending.removeValue(forKey: id)?.continuation
                }
                continuation?.resume(throwing: CancellationError())
            }
        }
        clock.now = { [self] in time.withLock { $0 } }
        return clock
    }

    /// The durations of the sleeps waiting now.
    var pending: [Duration] { state.withLock { $0.pending.values.map(\.duration) } }

    /// Ends every waiting sleep.
    func fire() {
        let continuations = state.withLock { state in
            defer { state.pending = [:] }
            return state.pending.values.map(\.continuation)
        }
        for continuation in continuations { continuation.resume() }
    }
}

/// What a ``SyncTarget`` received.
final class TargetLog: Sendable {
    /// Whose request a refresh was (``SyncScheduler/refresh(manual:)``).
    enum Refresh: Hashable, Sendable {
        /// The user's own: pull to refresh, ⌘R, Sync Now.
        case manual
        /// One the app started itself: it waits for the server's `Retry-After`.
        case automatic
    }

    private let state = Mutex<(triggers: [SyncTrigger], refreshes: [Refresh], cancels: Int, holds: [Bool])>(
        ([], [], 0, []))

    var triggers: [SyncTrigger] { state.withLock { $0.triggers } }
    var refreshes: Int { state.withLock { $0.refreshes.count } }
    /// Every refresh, in order.
    var refreshKinds: [Refresh] { state.withLock { $0.refreshes } }
    var cancels: Int { state.withLock { $0.cancels } }
    /// Whether automatic runs were to be held, each time the target was told.
    var holds: [Bool] { state.withLock { $0.holds } }

    var target: SyncTarget {
        SyncTarget(
            trigger: { [self] trigger in state.withLock { $0.triggers.append(trigger) } },
            refresh: { [self] manual in state.withLock { $0.refreshes.append(manual ? .manual : .automatic) } },
            cancelScheduledRuns: { [self] in state.withLock { $0.cancels += 1 } },
            setAutomaticRunsHeld: { [self] isHeld in state.withLock { $0.holds.append(isHeld) } })
    }
}

@MainActor
func waitUntil(_ condition: @MainActor () async -> Bool) async throws {
    for _ in 0..<300 {
        if await condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    Issue.record("condition not met in time")
}

@MainActor
@Suite("Sync triggers (WP-24)")
struct SyncSchedulerTests {
    let sleeper = ManualSleeper()
    let log = TargetLog()

    func scheduler() -> SyncScheduler {
        SyncScheduler(clock: sleeper.clock)
    }

    @Test("Attaching sends .launch once; nothing is sent without a target")
    func launch() async {
        let scheduler = scheduler()
        scheduler.setSceneActive(true)
        scheduler.networkPathChanged(isSatisfied: false)
        scheduler.networkPathChanged(isSatisfied: true)
        #expect(!scheduler.isAttached)
        scheduler.attach(log.target)
        await scheduler.waitUntilTriggersSent()
        #expect(scheduler.isAttached)
        #expect(log.triggers == [.launch])
    }

    @Test("A scene becoming active sends .foreground; repeats and inactive scenes send nothing")
    func foreground() async {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        scheduler.setSceneActive(true)
        scheduler.setSceneActive(false)
        scheduler.setSceneActive(false)
        scheduler.setSceneActive(true)
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .foreground, .foreground])
    }

    @Test(".periodic every 30 s while active; the poll stops when the app is no longer active")
    func poll() async throws {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        // Not active: no poll.
        await Task.yield()
        #expect(sleeper.pending.isEmpty)

        scheduler.setSceneActive(true)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        sleeper.fire()
        try await waitUntil { log.triggers.filter { $0 == .periodic }.count == 1 }
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        sleeper.fire()
        try await waitUntil { log.triggers.filter { $0 == .periodic }.count == 2 }

        scheduler.setSceneActive(false)
        try await waitUntil { sleeper.pending.isEmpty }
        sleeper.fire()
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .foreground, .periodic, .periodic])
    }

    @Test("The poll relaxes to 5 min while a live channel is connected")
    func liveChannelPoll() async throws {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        scheduler.setLiveChannelConnected(true)
        #expect(scheduler.pollInterval == .seconds(300))
        try await waitUntil { sleeper.pending == [.seconds(300)] }
        scheduler.setLiveChannelConnected(false)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
    }

    @Test(".networkAvailable only when the path becomes satisfied after being unsatisfied")
    func network() async {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        scheduler.networkPathChanged(isSatisfied: true)
        scheduler.networkPathChanged(isSatisfied: true)
        scheduler.networkPathChanged(isSatisfied: false)
        scheduler.networkPathChanged(isSatisfied: false)
        scheduler.networkPathChanged(isSatisfied: true)
        scheduler.networkPathChanged(isSatisfied: true)
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .networkAvailable])
    }

    @Test("Refresh waits for the target's full sync and passes on whose request it is; without a target it returns at once")
    func refresh() async {
        let scheduler = scheduler()
        await scheduler.refresh()
        #expect(log.refreshes == 0)
        scheduler.attach(log.target)
        await scheduler.refresh()
        #expect(log.refreshKinds == [.manual], "pull to refresh and ⌘R are the user's own request")
        await scheduler.refresh(manual: false)
        #expect(log.refreshKinds == [.manual, .automatic])
    }

    @Test("Detaching stops the triggers and the poll and hands back the target")
    func detach() async throws {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        try await waitUntil { !sleeper.pending.isEmpty }
        await scheduler.waitUntilTriggersSent()
        let detached = try #require(scheduler.detach())
        #expect(!scheduler.isAttached)
        #expect(scheduler.detach() == nil)
        try await waitUntil { sleeper.pending.isEmpty }
        scheduler.setSceneActive(false)
        scheduler.setSceneActive(true)
        scheduler.networkPathChanged(isSatisfied: false)
        scheduler.networkPathChanged(isSatisfied: true)
        await scheduler.refresh()
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.launch, .foreground])
        #expect(log.refreshes == 0)
        await detached.cancelScheduledRuns()
        #expect(log.cancels == 1)
    }

    @Test("Paused (Sign in again): no trigger, no poll and no refresh; resuming restarts the poll")
    func paused() async throws {
        let scheduler = scheduler()
        scheduler.setPaused(true)
        #expect(scheduler.isPaused)
        scheduler.attach(log.target)
        scheduler.setSceneActive(true)
        scheduler.networkPathChanged(isSatisfied: false)
        scheduler.networkPathChanged(isSatisfied: true)
        await scheduler.refresh()
        await Task.yield()
        #expect(sleeper.pending.isEmpty, "No poll while paused")
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers.isEmpty)
        #expect(log.refreshes == 0)
        #expect(scheduler.isAttached, "The target stays attached")

        scheduler.setPaused(false)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        sleeper.fire()
        try await waitUntil { log.triggers == [.periodic] }
        await scheduler.refresh()
        #expect(log.refreshes == 1)

        // Pausing again stops the running poll; a sleep that still ends sends nothing.
        scheduler.setPaused(true)
        try await waitUntil { sleeper.pending.isEmpty }
        sleeper.fire()
        scheduler.setSceneActive(false)
        scheduler.setSceneActive(true)
        await scheduler.waitUntilTriggersSent()
        #expect(log.triggers == [.periodic])
    }

    @Test("A new target gets .launch and the running poll")
    func reattach() async throws {
        let scheduler = scheduler()
        scheduler.setSceneActive(true)
        #expect(sleeper.pending.isEmpty)
        scheduler.attach(log.target)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        scheduler.detach()
        let second = TargetLog()
        scheduler.attach(second.target)
        try await waitUntil { sleeper.pending == [.seconds(30)] }
        sleeper.fire()
        try await waitUntil { second.triggers == [.launch, .periodic] }
        #expect(log.triggers == [.launch])
    }

    // MARK: - Holding automatic runs during a review (issue #81)

    @Test("Automatic runs stay held until the last of several windows is done")
    func holdsOfSeveralWindows() async throws {
        let scheduler = scheduler()
        #expect(await scheduler.hold() == nil, "Nothing syncs, so nothing is held")
        scheduler.attach(log.target)
        let first = try #require(await scheduler.hold())
        #expect(log.holds == [true], "Held once the call returns")
        let second = try #require(await scheduler.hold())
        first.end()
        first.end()
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true])
        second.end()
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true, false])
    }

    @Test("A window that goes away without a word leaves nothing held")
    func abandonedHold() async throws {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        var hold = await scheduler.hold()
        #expect(hold != nil)
        #expect(log.holds == [true])
        hold = nil
        try await waitUntil { log.holds == [true, false] }
    }

    @Test("Ending every hold leaves later ones alone, and holds end while paused too")
    func endingEveryHold() async throws {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        let first = try #require(await scheduler.hold())
        let second = try #require(await scheduler.hold())
        scheduler.endHolds()
        let next = try #require(await scheduler.hold())
        #expect(log.holds == [true, false, true])
        first.end()
        second.end()
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true, false, true])
        scheduler.setPaused(true)
        next.end()
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true, false, true, false])
    }

    @Test("Another account starts without the holds of the one before, which catches up on nothing")
    func holdsEndWithTheirAccount() async throws {
        let scheduler = scheduler()
        scheduler.attach(log.target)
        let old = try #require(await scheduler.hold())
        scheduler.detach()
        let other = TargetLog()
        scheduler.attach(other.target)
        old.end()
        await scheduler.waitUntilTriggersSent()
        #expect(log.holds == [true])
        #expect(other.holds.isEmpty)
        #expect(other.triggers == [.launch])

        let hold = try #require(await scheduler.hold())
        old.end()
        await scheduler.waitUntilTriggersSent()
        #expect(other.holds == [true])
        hold.end()
        await scheduler.waitUntilTriggersSent()
        #expect(other.holds == [true, false])
    }
}

@Suite("Launch mode (WP-24)")
struct AppLaunchModeTests {
    @Test("Live by default, with or without a stored account; --live changes nothing")
    func liveByDefault() {
        #expect(AppLaunchMode.resolve(arguments: [], fixtureScenario: nil, allowsTestModes: true) == .live)
        #expect(AppLaunchMode.resolve(arguments: ["--live"], fixtureScenario: nil, allowsTestModes: true) == .live)
    }

    @Test("--fixtures and a fixture scenario run on fixtures; the sign-in arguments on fake auth")
    func testModes() {
        #expect(
            AppLaunchMode.resolve(arguments: ["--fixtures"], fixtureScenario: nil, allowsTestModes: true)
                == .fixtures)
        #expect(AppLaunchMode.resolve(arguments: [], fixtureScenario: "offline", allowsTestModes: true) == .fixtures)
        #expect(
            AppLaunchMode.resolve(arguments: ["--fixtures", "--live"], fixtureScenario: nil, allowsTestModes: true)
                == .fixtures)
        #expect(
            AppLaunchMode.resolve(
                arguments: ["--fixtures", "--sign-in-scenario=accessDenied"], fixtureScenario: nil,
                allowsTestModes: true) == .fakeSignIn)
        #expect(
            AppLaunchMode.resolve(arguments: ["--show-sign-in"], fixtureScenario: nil, allowsTestModes: true)
                == .fakeSignIn)
    }

    @Test("A build without test modes always runs live")
    func releaseIsLive() {
        for arguments in [["--fixtures"], ["--show-sign-in"], ["--sign-in-scenario=offline"], []] {
            #expect(
                AppLaunchMode.resolve(arguments: arguments, fixtureScenario: "sample", allowsTestModes: false)
                    == .live)
        }
    }
}
