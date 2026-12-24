import Foundation
import OpenTodoRepository

/// Which of the iPhone's two background tasks a run is in (issue #377).
public enum BackgroundSyncKind: Hashable, Sendable {
    /// `BGAppRefreshTask`: about 30 s, whenever iOS grants one.
    case refresh
    /// `BGProcessingTask` that requires a network: minutes, typically while the iPhone is
    /// idle or charging.
    case processing
}

/// When the app asks to sync without being in front (issue #377). The system decides
/// whether and when an iPhone task really runs; these are only the earliest starts asked
/// for.
public enum BackgroundSyncSchedule {
    /// iPhone, `BGAppRefreshTask`: at the earliest 15 min after the request.
    public static let refreshEarliestStart: TimeInterval = 15 * 60
    /// iPhone, `BGProcessingTask`: at the earliest an hour after the request.
    public static let processingEarliestStart: TimeInterval = 60 * 60
    /// Mac: the poll while the app runs without an active window, about every 5 min.
    public static let macPollInterval: TimeInterval = 5 * 60
    /// Mac: how far the system may move a poll to save energy.
    public static let macPollTolerance: TimeInterval = 60
    /// Mac: the full refresh (sync, reminders, badge), about every hour.
    public static let macRefreshInterval: TimeInterval = 60 * 60

    /// The earliest start asked for a task of `kind`.
    public static func earliestStart(for kind: BackgroundSyncKind) -> TimeInterval {
        switch kind {
        case .refresh: refreshEarliestStart
        case .processing: processingEarliestStart
        }
    }
}

/// The iPhone's two background requests (issue #377): the refresh and the longer run that
/// needs a network. They are asked for together, and one that the system refuses never
/// keeps the other from being asked.
public struct BackgroundSyncRequests: Sendable {
    public let refresh: BackgroundRefreshRequests
    public let processing: BackgroundRefreshRequests

    public init(refresh: BackgroundRefreshRequests, processing: BackgroundRefreshRequests) {
        self.refresh = refresh
        self.processing = processing
    }

    /// The requests of `kind`.
    public func requests(for kind: BackgroundSyncKind) -> BackgroundRefreshRequests {
        switch kind {
        case .refresh: refresh
        case .processing: processing
        }
    }

    /// Asks for the next run of both; which requests the system took. A request replaces
    /// the pending one of the same task.
    @discardableResult
    public func scheduleNext(now: Date = Date()) -> (refresh: Bool, processing: Bool) {
        (refresh.scheduleNext(now: now), processing.scheduleNext(now: now))
    }
}

/// Sends the account's pending changes when the app goes to the background (issue #377),
/// inside background time the system grants (`UIApplication.beginBackgroundTask` on
/// iPhone): without it iOS suspends the app within seconds, before a change made just
/// before (debounced 250 ms, or waiting for a retry) has left.
///
/// - A sync run starts only when something waits to be sent: `prepare` first takes in the
///   extensions' queue (which stores its commands in the outbox), then `hasPendingChanges`
///   asks the outbox. With nothing pending the background time is given back at once and
///   no request leaves the device; the next background run brings the server's changes.
/// - One flush at a time: going to the background again while one runs starts nothing.
/// - Nothing is asked of the system while ``mayRun`` says no (signed out, "Sign in again"
///   pending, and no other account that could send).
/// - The background time is ended exactly once: when the flush is done, or at once when
///   the system says the time is up; then the flush is cancelled and `cancel` stops what
///   the sync engine has scheduled. An exchange on the wire finishes or is dropped; each
///   applies in one transaction, so nothing is half written.
@MainActor
public final class BackgroundFlush {
    /// The system's background time.
    public struct System: Sendable {
        /// Asks for background time; `expired` is called when it is up. Returns the
        /// system's token for ``end``, or `nil` when the system grants none (the flush
        /// then still starts, and finishes whenever the app runs next).
        public var begin: @MainActor @Sendable (_ expired: @escaping @MainActor @Sendable () -> Void) -> Int?
        /// Gives the background time back.
        public var end: @MainActor @Sendable (Int) -> Void

        public init(
            begin: @escaping @MainActor @Sendable (_ expired: @escaping @MainActor @Sendable () -> Void) -> Int?,
            end: @escaping @MainActor @Sendable (Int) -> Void
        ) {
            self.begin = begin
            self.end = end
        }
    }

    private let system: System
    private let mayRun: @MainActor @Sendable () -> Bool
    private let prepare: @MainActor @Sendable () async -> Void
    private typealias Action = @MainActor @Sendable () async -> Void
    private struct Run {
        let sendIfNeeded: Action
        let cancel: Action
    }

    /// Bind the send and the expiration to the same account before intake can suspend.
    private let makeRun: @MainActor () -> Run
    private var cancelRun: Action?
    private var work: Task<Void, Never>?
    private var token: Int?
    /// Changes with every flush, so a late expiration never ends a later flush's time.
    private var generation = 0

    /// `true` while a flush runs.
    public var isRunning: Bool { work != nil }

    /// - Parameters:
    ///   - mayRun: whether anything may be sent at all (an open account that needs no
    ///     sign-in).
    ///   - prepare: runs first (the extensions' queue goes into the outbox).
    ///   - hasPendingChanges: whether the outbox holds something to send, asked after
    ///     `prepare`; `flush` runs only then.
    ///   - flush: the sync run.
    ///   - cancel: stops what the sync engine has scheduled when the time is up.
    public init(
        system: System,
        mayRun: @escaping @MainActor @Sendable () -> Bool,
        prepare: @escaping @MainActor @Sendable () async -> Void = {},
        hasPendingChanges: @escaping @MainActor @Sendable () async -> Bool,
        flush: @escaping @MainActor @Sendable () async -> Void,
        cancel: @escaping @MainActor @Sendable () async -> Void
    ) {
        self.system = system
        self.mayRun = mayRun
        self.prepare = prepare
        makeRun = {
            Run(
                sendIfNeeded: {
                    if await hasPendingChanges(), !Task.isCancelled { await flush() }
                },
                cancel: cancel)
        }
    }

    /// The flush for a live account session: `before` (the extensions' queue), then, only
    /// when the account's outbox holds something to send, a sync run through the session's
    /// ``SyncScheduler``; only while an account is open and needs no new sign-in
    /// (``BackgroundSyncGate``). The accounts that are not open send what waits in their own
    /// outboxes at the same time (issue #60, ``AccountSession/sendInactiveChanges()``), also
    /// while the open one can't, and whether reminders are on or not.
    ///
    /// - Parameter hasPendingChanges: by default the open ``LiveRepository``'s
    ///   ``LiveRepository/hasChangesToSend()`` (`false` for any other repository).
    public init(
        system: System, session: AccountSession,
        before: @escaping @MainActor @Sendable () async -> Void = {},
        hasPendingChanges: (@MainActor @Sendable () async -> Bool)? = nil
    ) {
        self.system = system
        let mayRunOpen: @MainActor @Sendable () -> Bool = {
            BackgroundSyncGate.mayRun(isAttached: session.sync.isAttached, status: session.account?.status)
        }
        mayRun = { mayRunOpen() || session.maySendInactiveChanges }
        prepare = before
        makeRun = {
            let account = session.account?.id
            let live = session.repository as? LiveRepository
            let pending = hasPendingChanges ?? { await live?.hasChangesToSend() ?? false }
            return Run(
                sendIfNeeded: {
                    async let others: Void = session.sendInactiveChanges()
                    if mayRunOpen(), session.account?.id == account,
                        (session.repository as? LiveRepository) === live, await pending(), !Task.isCancelled,
                        session.account?.id == account, (session.repository as? LiveRepository) === live
                    {
                        await session.sync.refresh(manual: false)
                    }
                    await others
                },
                cancel: {
                    await live?.syncEngine.cancelScheduledRuns()
                    await session.cancelInactiveScheduledRuns()
                })
        }
    }

    /// The app went to the background. `true` when the check for pending changes started
    /// (inside background time, so the app is not suspended in the middle of it); whether
    /// a sync run follows depends on what waits to be sent.
    @discardableResult
    public func start() -> Bool {
        guard work == nil, mayRun() else { return false }
        generation += 1
        let id = generation
        let run = makeRun()
        cancelRun = run.cancel
        work = Task {
            if !Task.isCancelled { await prepare() }
            if !Task.isCancelled { await run.sendIfNeeded() }
            finished(id)
        }
        token = system.begin { [weak self] in self?.expired(id) }
        // A system that expires the grant inside begin has only now returned its token.
        if work == nil { endBackgroundTime() }
        return true
    }

    /// Waits for the running flush, if any (tests).
    public func waitUntilDone() async {
        await work?.value
    }

    private func finished(_ id: Int) {
        guard id == generation, work != nil else { return }
        work = nil
        cancelRun = nil
        endBackgroundTime()
    }

    private func expired(_ id: Int) {
        guard id == generation, let work else { return }
        work.cancel()
        self.work = nil
        let cancel = cancelRun
        cancelRun = nil
        endBackgroundTime()
        Task { await cancel?() }
    }

    private func endBackgroundTime() {
        guard let token else { return }
        self.token = nil
        system.end(token)
    }
}

/// What the app's life outside its windows means for sync (issue #377): every moment the
/// next iPhone background run is asked for, the flush on the way to the background, and
/// the Mac's triggers while the app runs without a window. The app only reports the
/// events; the decisions are here and in ``SyncScheduler``, ``LiveUpdates`` and
/// ``BackgroundFlush``.
///
/// Nothing here pretends to be push: a closed app learns of changes on the server only
/// when the system runs one of its background tasks.
@MainActor
public final class BackgroundSyncLifecycle {
    private let sync: SyncScheduler?
    private let live: LiveUpdates?
    private let flush: BackgroundFlush?
    private let scheduleNext: @MainActor @Sendable () -> Void

    /// - Parameters:
    ///   - sync, live: the live account's triggers and stream; `nil` on fixture data.
    ///   - flush: the flush on the way to the background (iPhone); `nil` where the app
    ///     keeps running (Mac) and on fixture data.
    ///   - scheduleNext: asks the system for the next background runs (iPhone); it
    ///     replaces pending requests, so asking often is safe.
    public init(
        sync: SyncScheduler?, live: LiveUpdates?, flush: BackgroundFlush? = nil,
        scheduleNext: @escaping @MainActor @Sendable () -> Void
    ) {
        self.sync = sync
        self.live = live
        self.flush = flush
        self.scheduleNext = scheduleNext
    }

    /// The app started (also a launch in the background): ask for the next run.
    public func launched() {
        scheduleNext()
    }

    /// An account's repository opened (sign-in, another account, "Sign in again" done):
    /// ask for the next run.
    public func accountOpened() {
        scheduleNext()
    }

    /// The app went to the background: ask for the next run, and send what is pending
    /// (nothing is sent when nothing is).
    public func enteredBackground() {
        scheduleNext()
        flush?.start()
    }

    /// The Mac's poll timer fired (``BackgroundSyncSchedule/macPollInterval``).
    public func pollTimerFired() {
        sync?.backgroundPoll()
    }

    /// The computer woke from sleep: the stream reconnects at once and a run starts.
    public func systemDidWake() {
        sync?.systemDidWake()
        live?.systemDidWake()
    }
}
