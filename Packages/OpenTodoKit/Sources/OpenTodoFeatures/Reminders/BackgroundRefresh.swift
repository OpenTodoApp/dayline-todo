import Foundation
import OpenTodoCredentials
import OpenTodoRepository
import Synchronization

/// What one background refresh does, in order (issues #156 and #377). On iPhone it runs
/// in a `BGAppRefreshTask` or, with more time and only with a network, in a
/// `BGProcessingTask` (``BackgroundSyncKind``); on the Mac about hourly while the app runs.
public struct BackgroundRefreshSteps: Sendable {
    /// A real sync run of the signed-in account, with the sync engine's own rules (runs
    /// never overlap); nothing while signed out or while "Sign in again" is pending. The
    /// run, and the rest of it when it yields, belongs to this step: cancelling the step
    /// gives it up (audit R3).
    public var sync: @Sendable () async -> Void
    /// Stops what the sync engine has scheduled when the time is up, and the runs it started
    /// itself (``SyncEngine/cancelScheduledRuns()``). A run nobody else waits for cancels its
    /// request on the wire and fetches no further page; a transaction it started commits, so
    /// nothing is half written and the next run goes on from the stored cursor and outbox. A
    /// run a foreground caller waits for goes on.
    public var cancelSync: @Sendable () async -> Void
    /// Makes the reminder notifications, and the count on the app icon (issue #308), match
    /// the local copy.
    public var reschedule: @Sendable () async -> Void
    /// Hands what the run brought to what shows it outside the app (issue #377): the
    /// widgets' Today state and timelines, and the Watch's snapshot. Skipped when the run
    /// expires first.
    public var publish: @Sendable () async -> Void
    /// Asks the system for the next refresh.
    public var scheduleNext: @Sendable () -> Void

    public init(
        sync: @escaping @Sendable () async -> Void,
        cancelSync: @escaping @Sendable () async -> Void,
        reschedule: @escaping @Sendable () async -> Void,
        publish: @escaping @Sendable () async -> Void = {},
        scheduleNext: @escaping @Sendable () -> Void
    ) {
        self.sync = sync
        self.cancelSync = cancelSync
        self.reschedule = reschedule
        self.publish = publish
        self.scheduleNext = scheduleNext
    }

    /// A run with nothing to refresh (no live session: fixture data). It still asks for
    /// the next run, so background runs go on whatever a run found (issue #377).
    public static func idle(scheduleNext: @escaping @Sendable () -> Void) -> BackgroundRefreshSteps {
        BackgroundRefreshSteps(sync: {}, cancelSync: {}, reschedule: {}, scheduleNext: scheduleNext)
    }
}

/// One background refresh: (1) a sync run, (2) the reminder notifications, (3) the widgets
/// and the Watch, (4) the next refresh request; then it reports success.
///
/// When the system says the time is up (``expire()``, from the task's expiration handler),
/// the run stops at once: the remaining steps are skipped, the step's task is cancelled
/// (its sync run loses this owner at once), the sync engine's scheduled runs are cancelled,
/// the next refresh is still requested (so background refreshes go on), and ``run()``
/// returns `false` (`setTaskCompleted(success: false)`). ``run()`` returns exactly once, and
/// the next refresh is requested exactly once, also when the time is up before the run
/// started, while the account's database still opens, or as the last step ends.
public final class BackgroundRefreshRun: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Bool, Never>?
        var result: Bool?
        var work: Task<Void, Never>?
        var hasStarted = false
    }

    private let steps: BackgroundRefreshSteps
    private let state = Mutex(State())

    public init(steps: BackgroundRefreshSteps) {
        self.steps = steps
    }

    /// Runs the steps; `true` when all of them ran, `false` when the run expired first.
    /// A second call returns the first call's result.
    public func run() async -> Bool {
        await withCheckedContinuation { continuation in
            let steps = steps
            let existingResult = state.withLock { state -> Bool? in
                if let result = state.result { return result }
                // One run per system task.
                if state.hasStarted { return false }
                state.hasStarted = true
                state.continuation = continuation
                state.work = Task { [weak self] in
                    // The lock also orders this check after the task has been registered.
                    guard self?.state.withLock({ $0.result == nil }) == true, !Task.isCancelled else { return }
                    await steps.sync()
                    guard !Task.isCancelled else { return }
                    await steps.reschedule()
                    guard !Task.isCancelled else { return }
                    await steps.publish()
                    guard !Task.isCancelled else { return }
                    self?.finish(true)
                }
                return nil
            }
            if let existingResult { continuation.resume(returning: existingResult) }
        }
    }

    /// The system's expiration handler: stop now and report `false`.
    public func expire() {
        guard finish(false) else { return }
        let cancelSync = steps.cancelSync
        Task { await cancelSync() }
    }

    /// Records the result, requests the next refresh and resumes ``run()``; `false` when
    /// a result was recorded before.
    @discardableResult
    private func finish(_ success: Bool) -> Bool {
        let completed = state.withLock { state -> (CheckedContinuation<Bool, Never>?, Task<Void, Never>?)? in
            guard state.result == nil else { return nil }
            state.result = success
            defer {
                state.continuation = nil
                state.work = nil
            }
            return (state.continuation, state.work)
        }
        guard let (continuation, work) = completed else { return false }
        if !success { work?.cancel() }
        steps.scheduleNext()
        continuation?.resume(returning: success)
        return true
    }
}

extension BackgroundRefreshSteps {
    /// The steps for the live app: a sync run through the session's ``SyncScheduler``
    /// (only while an account is open and needs no new sign-in), then the reminders, the
    /// app icon's count (`badge`) and the team notifications of what the run pulled (issue #159).
    ///
    /// - Parameters:
    ///   - kind: `.processing` (the iPhone's `BGProcessingTask`, issue #377) has minutes
    ///     instead of seconds: after the first run it waits for the engine's debounced and
    ///     queued runs and syncs once more, so what the first run could not finish (a
    ///     transient failure, changes stored meanwhile) gets a second try.
    ///   - beforeSync: runs before the sync run, under the same rules (the extensions'
    ///     queue is taken into the repository, so its changes go out with this run).
    ///   - publish: ``BackgroundRefreshSteps/publish``; only for the account the steps
    ///     were made for.
    @MainActor
    public static func live(
        session: AccountSession, reminders: ReminderCoordinator, badge: AppBadgeModel? = nil,
        teamNotifications: TeamNotificationCoordinator? = nil,
        locationReminders: LocationReminderCoordinator? = nil,
        kind: BackgroundSyncKind = .refresh,
        beforeSync: @escaping @MainActor @Sendable () async -> Void = {},
        publish: @escaping @MainActor @Sendable () async -> Void = {},
        scheduleNext: @escaping @Sendable () -> Void
    ) -> BackgroundRefreshSteps {
        let started = ContinuousClock.now
        let accountID = session.account?.id
        let opened = RepositoryOfRun(session: session)
        return BackgroundRefreshSteps(
            sync: { @MainActor in
                // iOS starts the app for this run: its database may still be opening.
                await opened.waitUntilOpened()
                let live = opened.live
                // The time may have ended while it opened (audit R3): nothing is taken in or sent.
                guard !Task.isCancelled, session.account?.id == accountID,
                    (session.repository as? LiveRepository) === live,
                    BackgroundSyncGate.mayRun(isAttached: session.sync.isAttached, status: session.account?.status)
                        // The extensions may have saved something for one of the others (issue #60).
                        || session.maySendInactiveChanges
                else { return }
                await beforeSync()
                guard !Task.isCancelled, session.account?.id == accountID, opened.isCurrent,
                    BackgroundSyncGate.mayRun(isAttached: session.sync.isAttached, status: session.account?.status)
                else { return }
                // Not the user's request: it waits for the server's Retry-After.
                await session.sync.refresh(manual: false)
                guard kind == .processing, !Task.isCancelled else { return }
                await live?.waitUntilIdle()
                // The first run may have found that the account needs a new sign-in.
                guard !Task.isCancelled, session.account?.id == accountID,
                    (session.repository as? LiveRepository) === live,
                    BackgroundSyncGate.mayRun(isAttached: session.sync.isAttached, status: session.account?.status)
                else { return }
                await session.sync.refresh(manual: false)
            },
            cancelSync: { @MainActor in
                await opened.live?.syncEngine.cancelScheduledRuns()
                await session.cancelInactiveScheduledRuns()
            },
            reschedule: { @MainActor in
                // Also without reminders: a task from Siri or the share sheet may wait there.
                if session.account?.id == accountID, !Task.isCancelled {
                    await session.refreshInactiveAccounts(for: reminders.settings)
                }
                guard session.account?.id == accountID, opened.isCurrent, !Task.isCancelled
                else { return }
                // The run may have found an encrypted account locked or unlocked: what follows
                // it has to know before the notifications and the count are written.
                session.updateEncryptedSessionStatus()
                await reminders.rescheduleNow(reconcileSince: started)
                guard !Task.isCancelled else { return }
                if let locationReminders { await locationReminders.repick().value }
                guard !Task.isCancelled else { return }
                await badge?.updateNow()
                guard !Task.isCancelled else { return }
                await teamNotifications?.settle()
            },
            publish: { @MainActor in
                guard session.account?.id == accountID, opened.isCurrent, session.repository != nil,
                    !Task.isCancelled
                else { return }
                await publish()
            },
            scheduleNext: scheduleNext)
    }
}

/// The repository a background run works on: the one that is open when the run is made, or
/// the same account's once its database, which is still opening then, is open.
@MainActor
private final class RepositoryOfRun {
    private let session: AccountSession
    private let account: AccountID?
    private var isOpening: Bool
    private(set) var live: LiveRepository?

    init(session: AccountSession) {
        self.session = session
        account = session.account?.id
        isOpening = session.isOpeningDatabase
        live = session.repository as? LiveRepository
    }

    func waitUntilOpened() async {
        guard isOpening else { return }
        await session.waitUntilOpened()
        isOpening = false
        if session.account?.id == account { live = session.repository as? LiveRepository }
    }

    /// Whether the session still has the run's repository open.
    var isCurrent: Bool { (session.repository as? LiveRepository) === live }
}

/// Whether a background refresh may sync.
public enum BackgroundSyncGate {
    /// Only with an open repository (signed in) whose account needs no new sign-in: while
    /// "Sign in again" is pending the transport is paused and no request may leave.
    public static func mayRun(isAttached: Bool, status: AccountStatus?) -> Bool {
        isAttached && status == .active
    }
}
