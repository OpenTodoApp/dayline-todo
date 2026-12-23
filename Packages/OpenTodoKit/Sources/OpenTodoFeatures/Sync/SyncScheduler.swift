import Foundation
import Observation
import OpenTodoRepository
import OpenTodoSync

/// Where a ``SyncScheduler`` sends its triggers: the signed-in account's repository.
package struct SyncTarget: Sendable {
    /// Reports a reason to sync (``SyncEngine/trigger(_:)``); returns at once.
    package var trigger: @Sendable (SyncTrigger) async -> Void
    /// Runs a full sync now and waits for it: `true` for the user's own request (pull to
    /// refresh, ⌘R), `false` for a run the app starts itself, which waits for the server's
    /// `Retry-After` (``SyncEngine/sync(manual:)``) and stays with the rest of a yielded
    /// run (``SyncEngine/syncFollowingContinuations(manual:)``, audit R3). Cancelling the
    /// caller gives the run up: a run nobody else waits for stops.
    package var refresh: @Sendable (_ manual: Bool) async -> Void
    /// Stops the engine's pending debounce and retry timers (sign-out), and the runs it
    /// started itself that no caller waits for (``SyncEngine/cancelScheduledRuns()``).
    package var cancelScheduledRuns: @Sendable () async -> Void
    /// Holds the engine's automatic runs back, or lets them start again and catch up
    /// (``SyncEngine/setAutomaticRunsHeld(_:)``).
    package var setAutomaticRunsHeld: @Sendable (_ isHeld: Bool) async -> Void

    package init(
        trigger: @escaping @Sendable (SyncTrigger) async -> Void,
        refresh: @escaping @Sendable (_ manual: Bool) async -> Void,
        cancelScheduledRuns: @escaping @Sendable () async -> Void,
        setAutomaticRunsHeld: @escaping @Sendable (_ isHeld: Bool) async -> Void = { _ in }
    ) {
        self.trigger = trigger
        self.refresh = refresh
        self.cancelScheduledRuns = cancelScheduledRuns
        self.setAutomaticRunsHeld = setAutomaticRunsHeld
    }

    /// The triggers of a ``LiveRepository``'s ``SyncEngine``.
    package static func live(_ repository: LiveRepository) -> SyncTarget {
        SyncTarget(
            trigger: { await repository.syncEngine.trigger($0) },
            refresh: { manual in
                if manual {
                    await repository.refresh(manual: true)
                } else {
                    // The app's own runs often have only the time the system gave them (a
                    // background task, a notification's action): the rest of a yielded run
                    // belongs to them and ends with them, never fetching pages on its own.
                    await repository.syncEngine.syncFollowingContinuations(manual: false)
                }
            },
            cancelScheduledRuns: { await repository.syncEngine.cancelScheduledRuns() },
            setAutomaticRunsHeld: { await repository.syncEngine.setAutomaticRunsHeld($0) })
    }
}

/// One reason for sync to start nothing by itself: an open review of blocked changes in one
/// window (``AccountSession/holdAutomaticSync(reviewing:)``).
///
/// It ends with ``end()``, for every window at once when what is reviewed is no longer
/// offered (``SyncScheduler/endHolds()``) or the account closes, and in any case with its
/// last reference, so a window that goes away without a word leaves nothing held.
@MainActor
public final class SyncHold {
    fileprivate let id = UUID()
    private weak var scheduler: SyncScheduler?

    fileprivate init(_ scheduler: SyncScheduler) {
        self.scheduler = scheduler
    }

    /// Ends this hold; nothing when it has ended.
    public func end() {
        scheduler?.end(id)
    }

    deinit {
        let scheduler = scheduler
        let id = id
        Task { @MainActor in scheduler?.end(id) }
    }
}

/// Sleeping and the time, injected so that tests control the poll timer and the
/// live-updates stream's reconnects.
public struct SyncSchedulerClock: Sendable {
    public var sleep: @Sendable (Duration) async throws -> Void
    /// The time now: how long a live-updates connection stayed up (``LiveUpdates``).
    public var now: @Sendable () -> Date

    public init(
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// `Task.sleep`, allowed to be up to a tenth late (3 s of the 30 s poll, 30 s of the
    /// 5 min one, as much of a wait before the live-updates stream reconnects): none of
    /// them needs an exact time, and with a tolerance the system can fire the timer
    /// together with others instead of waking the device for it alone (issue #414).
    public static let system = SyncSchedulerClock { try await Task.sleep(for: $0, tolerance: $0 / 10) }
}

/// Turns what the app sees (launch, scenes becoming active, the network path, the user's
/// refresh) into the sync engine's triggers (docs/architecture.md, "Data flow"; upstream
/// docs/sync.md v1.15.0, "Exchange": "on `online`, when the tab becomes visible, … and
/// periodically (every 30 s, relaxed to 5 min while live updates are connected)").
///
/// - ``attach(_:)``: `.launch` once the account's repository is open.
/// - ``setSceneActive(_:)``: `.foreground` whenever the app becomes active, and
///   `.periodic` every 30 s while it is active (5 min while a live channel is connected).
/// - ``networkPathChanged(isSatisfied:)``: `.networkAvailable` when the path becomes
///   satisfied again (not for the first report: `.launch` covers that).
/// - ``liveWakeUp(cursor:)``: `.pushHint(cursor:)` from the live-updates stream
///   (``LiveUpdates``): an `ops` event, or a (re)connection with no cursor.
/// - ``backgroundPoll()``: `.periodic` from the Mac's 5 min timer while no scene is
///   active (issue #377); ``systemDidWake()``: `.networkAvailable` after sleep.
/// - ``refresh(manual:)``: a full sync the caller waits for: the user's own (pull to
///   refresh, ⌘R), or one the app starts itself (the background flush and refresh, Siri,
///   a notification's action), which waits for the server's `Retry-After`.
/// - ``setPaused(_:)``: no triggers, no poll and no refresh while the account needs a new
///   sign-in ("Sign in again", issue #139). Its transport is paused then, so every run
///   would only fail on the device; signing in again resumes the poll.
/// - ``hold()``: the engine starts nothing by itself, whatever the reason, while a window
///   reviews blocked changes (issue #81). Triggers are still sent; the engine catches up on
///   them once the last hold ended. The user's own ``refresh(manual:)`` runs as always.
/// - ``detach()``: no more triggers; the caller cancels the engine's scheduled runs
///   (sign-out).
///
/// Local changes are reported by `LiveRepository` itself. `.pushHint(cursor:)` comes only
/// from the live-updates stream (push is blocked upstream, server-contract.md, "Push");
/// ``LiveUpdates`` also calls ``setLiveChannelConnected(_:)`` while the stream delivers,
/// which relaxes the poll to 5 min.
///
/// The scheduler lives as long as the app; the target changes with the account. Triggers
/// reach the target in the order they were sent.
@Observable
@MainActor
public final class SyncScheduler {
    /// The poll interval in the foreground.
    public static let foregroundInterval: Duration = .seconds(30)
    /// The poll interval while a live channel is connected.
    public static let liveChannelInterval: Duration = .seconds(5 * 60)

    /// `true` while a repository is attached: refresh does something.
    public private(set) var isAttached = false
    /// `true` while the app is active (any scene is in the foreground).
    public private(set) var isSceneActive = false
    /// `true` while the live-updates stream is connected (``LiveUpdates``).
    public private(set) var isLiveChannelConnected = false
    /// `true` while the account needs a new sign-in (``setPaused(_:)``): nothing is sent.
    public private(set) var isPaused = false

    @ObservationIgnored private let clock: SyncSchedulerClock
    @ObservationIgnored private var target: SyncTarget?
    @ObservationIgnored private var isNetworkSatisfied: Bool?
    @ObservationIgnored private var poll: Task<Void, Never>?
    // A queued trigger must not outlive its attachment, even after rapid reattachment.
    @ObservationIgnored private var attachment = UUID()
    @ObservationIgnored private var lastSend: Task<Void, Never>?
    /// The holds that have not ended, one for each open review.
    @ObservationIgnored private var holds: Set<UUID> = []
    /// Whether the target was last told to hold its automatic runs back.
    @ObservationIgnored private var isTargetHeld = false

    public init(clock: SyncSchedulerClock = .system) {
        self.clock = clock
    }

    /// The poll interval now: 30 s, or 5 min while a live channel is connected.
    public var pollInterval: Duration {
        isLiveChannelConnected ? Self.liveChannelInterval : Self.foregroundInterval
    }

    // MARK: - Target

    /// Starts sending triggers to `target` (the repository is open): `.launch` at once,
    /// and the poll while the app is active. Replaces an attached target.
    package func attach(_ target: SyncTarget) {
        attachment = UUID()
        forgetHolds()
        self.target = target
        isAttached = true
        send(.launch)
        restartPoll()
    }

    /// Stops sending triggers and returns the target that was attached, so the caller can
    /// cancel its scheduled runs (``SyncTarget/cancelScheduledRuns``) before deleting its
    /// data. Every hold ends; the detached target is not told, so that it does not catch up
    /// on a closed account.
    @discardableResult
    package func detach() -> SyncTarget? {
        let detached = target
        attachment = UUID()
        forgetHolds()
        target = nil
        isAttached = false
        restartPoll()
        return detached
    }

    // MARK: - Events

    /// The app became active (`.foreground` and the poll) or stopped being active (the
    /// poll stops). Repeats of the same state do nothing.
    public func setSceneActive(_ isActive: Bool) {
        guard isActive != isSceneActive else { return }
        isSceneActive = isActive
        if isActive { send(.foreground) }
        restartPoll()
    }

    /// The network path's status. `.networkAvailable` when it becomes satisfied after
    /// having been unsatisfied; the first report only records it.
    public func networkPathChanged(isSatisfied: Bool) {
        defer { isNetworkSatisfied = isSatisfied }
        if isSatisfied, isNetworkSatisfied == false { send(.networkAvailable) }
    }

    /// Pauses every trigger, the poll and ``refresh()`` while the account needs a new
    /// sign-in, and resumes them once it is signed in again (issue #139). While paused,
    /// the account's transport lets no request leave the device, so a run would only fail
    /// locally. An attached target stays attached. Resuming restarts the poll and sends
    /// nothing itself: whoever resumes runs the sync that is due (the account session
    /// retries the failed changes). Repeats of the same state do nothing.
    public func setPaused(_ isPaused: Bool) {
        guard isPaused != self.isPaused else { return }
        if isPaused { attachment = UUID() }
        self.isPaused = isPaused
        restartPoll()
    }

    /// Whether a live channel is connected: the poll relaxes to 5 min while it is.
    public func setLiveChannelConnected(_ isConnected: Bool) {
        guard isConnected != isLiveChannelConnected else { return }
        isLiveChannelConnected = isConnected
        restartPoll()
    }

    /// A wake-up from the live-updates stream: `.pushHint(cursor:)`. With a cursor the
    /// engine skips the run when it already has that cursor and nothing waits to be sent;
    /// `nil` (the stream (re)connected, so wake-ups may have been missed) always runs.
    /// Nothing is sent without a target or while paused.
    public func liveWakeUp(cursor: Int64?) {
        send(.pushHint(cursor: cursor))
    }

    /// The poll while no scene is active (issue #377): the Mac's timer, about every 5 min
    /// while the app runs, also without a window. Sends `.periodic`, upstream's cadence
    /// while the live channel is connected, and the fallback when the server offers no
    /// stream. Nothing while a scene is active (the poll above runs then), without a
    /// target or while paused. `true` when a trigger was sent.
    @discardableResult
    public func backgroundPoll() -> Bool {
        guard !isSceneActive, target != nil, !isPaused else { return false }
        send(.periodic)
        return true
    }

    /// The computer woke from sleep (issue #377): the timers slept with it, so the
    /// engine's backoff is cleared and a run starts at once (`.networkAvailable`). If the
    /// network is not back yet the run fails like any other and the path's next report
    /// starts another.
    public func systemDidWake() {
        send(.networkAvailable)
    }

    /// Runs a full sync and waits for it; returns at once without a target or while
    /// paused.
    ///
    /// - Parameter manual: `true` (the default) for the user's own request: pull to
    ///   refresh, ⌘R, Sync Now, Retry. A run the app starts itself passes `false`: the
    ///   background flush and refresh, a change from Siri, a Shortcut or a widget, a
    ///   notification's action, and the sync once the Keychain reads again when the app
    ///   becomes active (``AccountSession/recoverSignIn()``). It sends nothing before the
    ///   server's `Retry-After` has passed; the retry the engine armed for that time sends
    ///   the changes (docs/architecture.md, "Error taxonomy"). It also waits for the rest of
    ///   a yielded run, which belongs to it (``SyncTarget/refresh``).
    ///
    /// Cancelling the calling task gives the run up (audit R3): one nobody else waits for
    /// cancels its request and fetches no further page; a transaction in progress commits.
    public func refresh(manual: Bool = true) async {
        guard let target, !isPaused else { return }
        await target.refresh(manual)
    }

    /// Waits until every trigger sent so far has reached the target.
    public func waitUntilTriggersSent() async {
        await lastSend?.value
    }

    // MARK: - Holding automatic runs

    /// Keeps the target from running anything the user did not ask for until the returned
    /// hold ends, and returns once it does. With several holds, until the last one ends.
    /// `nil` without a target.
    package func hold() async -> SyncHold? {
        guard target != nil else { return nil }
        let hold = SyncHold(self)
        holds.insert(hold.id)
        updateTargetHold()
        await waitUntilTriggersSent()
        return hold
    }

    /// Ends every hold, in all windows: what they protected is gone.
    package func endHolds() {
        holds = []
        updateTargetHold()
    }

    fileprivate func end(_ hold: UUID) {
        guard holds.remove(hold) != nil else { return }
        updateTargetHold()
    }

    private func forgetHolds() {
        holds = []
        isTargetHeld = false
    }

    /// Tells the target when the first hold starts and the last one ends, in order with the
    /// triggers. Unlike them it is sent while paused too: a hold must never outlast its review.
    private func updateTargetHold() {
        let isHeld = !holds.isEmpty
        guard let target, isHeld != isTargetHeld else { return }
        isTargetHeld = isHeld
        let previous = lastSend
        lastSend = Task {
            await previous?.value
            await target.setAutomaticRunsHeld(isHeld)
        }
    }

    // MARK: - Private

    private func send(_ trigger: SyncTrigger) {
        guard let target, !isPaused else { return }
        let previous = lastSend
        lastSend = Task { [weak self, attachment] in
            await previous?.value
            guard let self, self.attachment == attachment, !self.isPaused else { return }
            await target.trigger(trigger)
        }
    }

    private func restartPoll() {
        poll?.cancel()
        poll = nil
        guard isSceneActive, target != nil, !isPaused else { return }
        let interval = pollInterval
        let sleep = clock.sleep
        poll = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    try await sleep(interval)
                } catch {
                    return
                }
                guard !Task.isCancelled, let self, !self.isPaused else { return }
                self.send(.periodic)
            }
        }
    }
}
