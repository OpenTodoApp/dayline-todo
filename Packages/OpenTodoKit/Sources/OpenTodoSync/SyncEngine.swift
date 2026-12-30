import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence

/// Keeps the local store and the OpenTodo server in sync with the official protocol
/// (`POST /api/v1/sync`; upstream docs/sync.md v1.15.0, docs/build-a-client.md "Path 3").
///
/// **One run** is the upstream client loop: plan a request from the outbox, send it with
/// the stored cursor, apply the answer in one store transaction, and "repeat while
/// `hasMore` or the outbox is not empty". Every exchange pushes and pulls; there is no
/// separate push or REST read.
///
/// **Atomicity.** Each step is one ``LocalStore`` transaction: (1) planning marks the
/// batch as sent; (2) applying an answer acknowledges or refuses the sent ops, records
/// the pulled ops by the winner rule, purges, rewrites the touched rows, and stores the
/// cursor, generation, clock and catch-up progress. A crash between any two steps leaves
/// the ops in the outbox with their IDs; the next run resends them and the server counts
/// them as duplicates, and pulls again from the stored cursor, which is idempotent.
///
/// **An overtaken answer.** An answer says what follows the place in the log its request asked from:
/// the server's generation, the cursor and the acknowledged catch-up page. A second engine on the
/// same store can move that place while the request is out, for example back to the start after a
/// restore. Stored then, the answer would skip pages, end a catch-up that goes on, or bring back
/// what a newer answer removed. So it counts as lost: nothing of it is stored, the sent ops keep
/// their IDs, and the run asks again from where the store is, as at its start. The list of shared
/// projects changes without the log. So an answer counts as lost, too, when another one was stored since
/// its request was planned and the two lists differ: an older list would delete a project that was
/// shared meanwhile, and no pull brings that back.
///
/// **Runs** never overlap. ``sync(manual:)`` joins a run that has not started yet, or
/// queues one after the current run, so a run always starts after the call.
/// ``trigger(_:)`` decides when to run: at once, debounced after a local change, or
/// skipped for a wake-up the device has already seen. After a transient failure the engine
/// retries with backoff (``SyncEngineConfiguration/retry``) until the policy gives up;
/// `offline` waits for ``SyncTrigger/networkAvailable``.
///
/// **A dropped connection** (`DroppedConnection`) is `offline` for the status, but the network
/// path may never have changed, and then no `.networkAvailable` follows. So it is retried like a
/// timeout: the same backoff and number of attempts, the server's version first, the same op IDs,
/// which the server recognises if it had applied them. If the network is really gone the
/// first retry fails on the device, as plain `offline`, and no further timer is armed.
///
/// **Who a run is for** (audit R3, `SyncRunOwners`). A run belongs to the callers that wait
/// for it (``sync(manual:)``, ``syncFollowingContinuations(manual:)``) and, when the engine
/// started it for its own reasons (a trigger, the debounce, a retry, the rest of a yielded
/// run), to the engine until ``cancelScheduledRuns()``. A caller whose task is cancelled
/// gives its run up at once. A run left without an owner is abandoned: the request on the
/// wire is cancelled, no further page is fetched, and a run that has not started never
/// sends. A store transaction it started still commits, so an answer the server gave is
/// kept, and the next run goes on from the stored cursor and outbox. Nothing is armed for an
/// abandoned run (no retry, no continuation); a `Retry-After` it received is still kept. A
/// caller that remains, such as the foreground's refresh, keeps the run going: the end of a
/// background task never cancels another caller's work.
///
/// **How a run ends** (audit R2). An exchange moves the run forward when the stored cursor
/// got newer, the answer is a catch-up page (`backfillSeq`) not acknowledged or seen before
/// in the run, it settled sent ops the exchange before had not (acknowledged, refused, kept
/// as failed), it restamped skewed ops, released held ones, or the server was restored
/// (once per run). Two exchanges in a row without any of it end the run as
/// ``SyncRunReport/Outcome/stalled``; an answer with a second new generation in the same run
/// is not applied, so the registers are not sent again a second time. Only `hasMore: false`
/// with nothing left to send is ``SyncRunReport/Outcome/completed``. A run that used up
/// ``SyncEngineConfiguration/maximumExchangesPerRun`` without stalling is
/// ``SyncRunReport/Outcome/yielded``: everything it applied is stored, and with automatic
/// sync the next run is queued at once, at most ``SyncEngineConfiguration/maximumContinuations``
/// in a row; ``cancelScheduledRuns()`` stops them.
///
/// **The server's `Retry-After`** (issue #31): no automatic run is sent before the time a
/// `429` named, at most an hour away; one retry is armed for that time while the retry
/// policy has attempts left. Only the user's own request (``sync(manual:)`` with `true`,
/// ``SyncTrigger/manual``, ``resetFailures()``) is sent before it. The wait is measured on
/// a monotonic clock, so setting the device's clock neither ends nor stretches it, and is
/// kept for the next launch (`sync_meta`), no longer than the server asked for.
///
/// **Held runs** (issue #81): while the user reviews changes that block an encrypted upload,
/// ``setAutomaticRunsHeld(_:)`` keeps every automatic run from starting, whatever asked for
/// it. One run follows for all of them once the review is over.
///
/// **A blocked request** (issues #31 and #14): a failure that is neither transient nor a
/// verdict of OpenTodo on the ops (a Cloudflare challenge, an HTML or proxy answer, a server
/// below the supported version, Access, a rejected token) marks the sent ops failed and
/// holds them. Later ops of the same entities wait behind them, other entities are sent.
/// The first exchange that succeeds afterwards, in this run or after a restart, makes the
/// held ops sendable again in outbox order; when they are blocked again the next attempt
/// waits (``SyncEngineConfiguration/heldRetryDelay``). Ops the server refused (413,
/// `invalid_op`, another refused request, `unknown_field`, a `rejected` reason) are never
/// sent again by the engine. The table and the limits for ops failed by earlier versions
/// are in `HeldOps`.
///
/// **The server's version** (issue #31). With a ``ServerVersionCheck`` the engine reads the
/// server's version (`GET /api/v1/health`) before the first exchange after a reconnect or a
/// changed server, as the sign-in does: before the first exchange of the engine (a launch,
/// a sign-in, another account and so another server), after ``SyncTrigger/networkAvailable``,
/// after a run that could not reach the server (`offline`, `certificate`, `tunnelUnavailable`,
/// `timeout`, `server`), and before the first exchange after a restore (a new `generation`)
/// re-sends the registers. Once read it holds for every page and run until one of these
/// happens again; several triggers at once share one check, and runs never overlap, so
/// neither do checks.
///
/// | The check finds | The run |
/// | --- | --- |
/// | a supported or newer version | goes on |
/// | no parsable version (`dev`), or an answer without one (a challenge, an HTML page) | goes on: an unknown version, as at sign-in |
/// | a version below the minimum, or no health route | stops with `contract(serverVersion:minimumVersion:)` |
/// | `offline`, `certificate`, `tunnelUnavailable`, `timeout`, `server`, `rateLimited` | stops with it: backoff and `Retry-After` as after an exchange |
/// | a sign-in error (Access, token) | goes on as before: the exchange meets it, its ops wait failed for the sign-in; the version is read once it works |
/// | a cancelled caller, credentials that cannot be read | ``SyncRunReport/Outcome/cancelled``, ``SyncRunReport/Outcome/credentialsUnavailable`` |
///
/// A run the check stopped sends nothing and pulls nothing: no op is marked sent or
/// failed, every op keeps its ID, the cursor stays. Until the check passes it is read again
/// before the next run. A server known to be below the minimum is not asked again by
/// automatic runs (poll, wake-up, local change, retry, the app's own runs): they stop with
/// its error and arm no retry. The user's own request (``sync(manual:)`` with `true`,
/// ``SyncTrigger/manual``, Retry with ``resetFailures()``), ``SyncTrigger/networkAvailable``
/// and the next launch read the version again; once the server is updated the queued ops
/// are sent with their IDs.
///
/// **Shared projects after a restore** (issue #81, docs/shared-project-restore-warning.md). A
/// restored server puts an item it does not know into the account of whoever sends it first.
/// While the account has shared projects, or has some withheld since a restore, the first request
/// of a run therefore carries no changes: its answer names the server's generation. (An account
/// that encrypts checks its access before every upload anyway.) If that answer takes something
/// away while changes wait, it is not stored: the next request carries the changes and brings the
/// same answer with their outcome. Before the first request, and
/// again after a restore, the engine asks whether withheld projects are proven to be the account's
/// own; at the end of a run it reads what such a proof needs later, once for each project. Both
/// count only when the next answer names the same generation, and a proof only once the pull that
/// follows is complete: a page of it can still say that the project was deleted.
///
/// **What the app must call:** ``trigger(_:)`` with `.launch` once the repository is
/// open, `.foreground` when a scene becomes active, `.networkAvailable` when the network
/// path becomes satisfied, `.pushHint(cursor:)` for a live-channel or push wake-up, and
/// `.periodic` from a 30 s timer while in the foreground (5 min while a live channel is
/// connected). `LiveRepository` sends `.localChange` itself.
public actor SyncEngine {
    private let store: any LocalStore
    private let transport: any SyncTransport
    /// Reads the server's version before writes go out (issue #31); `nil` never reads it.
    private let versionCheck: (any ServerVersionCheck)?
    /// Asks about the account's own shared projects (issue #81); `nil` never does.
    private let ownership: OwnershipCheck?
    private let clock: SyncEngineClock
    private let configuration: SyncEngineConfiguration
    private let broadcast = ActivityBroadcast()
    private let signals = TeamSignalBroadcast()

    /// The run queued last (it may be running or have ended).
    private var tail: RunHandle?
    private var queued: QueuedRun?
    /// Who each queued or running run is for (audit R3).
    private let owners = SyncRunOwners()
    private var debounce: (id: UUID, task: Task<Void, Never>, firstRequest: Date)?
    private var retryTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    /// Runs queued after a yielded run since the last run that a trigger or a caller started.
    private var continuations = 0
    /// Set by ``cancelScheduledRuns()``: no run is queued after a yielded one, and one queued
    /// already does not start. The next trigger, sync or Retry clears it.
    private var continuationsStopped = false
    /// Held ops that were sent again and blocked again, in a row; and the earliest time of
    /// the next release (`HeldOps`).
    private var blockedReleases = 0
    private var releaseNotBefore: ContinuousClock.Instant?
    /// Whether automatic runs wait for ``setAutomaticRunsHeld(_:)`` with `false`.
    private var automaticRunsAreHeld = false
    /// Whether a run was kept back or stopped by that: one is due when it ends.
    private var heldRunIsDue = false
    /// The server's `Retry-After` while it lasts (issue #31). Automatic triggers before it
    /// wait for the scheduled retry instead of sending; ``sync(manual:)`` with `true`,
    /// `.manual` and ``resetFailures()`` are the user's own request.
    private var serverRetryHint: ServerRetryHint?
    /// Changes whenever ``serverRetryHint`` is set or cleared, so a stored hint read
    /// meanwhile is not applied over a newer answer or Retry.
    private var serverRetryHintVersion = 0
    /// Whether the hint an earlier launch stored was read (or replaced) yet.
    private var restoredServerRetryHint = false
    /// What the store holds under ``serverRetryHintKey``, once known.
    private var storedServerRetryHint: StoredServerRetryHint?
    private var storedServerRetryHintIsKnown = false
    /// The write of the stored hint in progress. Writes follow one another, so the store
    /// ends with the latest hint.
    private var serverRetryHintWrite: Task<Void, Never>?
    private var recentDiagnostics: [SyncDiagnostic] = []
    /// What the last check of the server's version found (issue #31), "The server's version".
    private var serverCheck = ServerCheck.due(previousRefusal: nil)
    /// Changes whenever the check becomes due again, so a check that was on its way then
    /// does not count for the reconnect that happened meanwhile.
    private var serverCheckEpoch = 0
    /// Called at the end of every run that pulled ops of other devices (``afterPull``).
    private let afterPull: (@Sendable (SyncRunReport) async -> Void)?
    private var interruptedAfterPull = false
    /// The ops of which every attempt so far ended before anything was posted, each with its
    /// ``PendingOp/attempts`` then (issue #81, `recordUnposted(_:)`). It proves something only
    /// while the store holds exactly that count: a later attempt, or one of another process,
    /// raises the count first.
    ///
    /// The stored count is never lowered. The reviews of blocked changes are bound to it
    /// (``BlockedTextDiscard``, ``BlockedUploadGroup``), and a lower one would make an old
    /// review match again. Kept in memory only: after a restart these ops may have been sent.
    package private(set) var unpostedAttempts: [OpID: Int] = [:]
    /// How many answers of the server were stored since this engine was made. Each replaces the list
    /// of workspaces, so a higher number than before says that the list is a new one (issue #60).
    package private(set) var answersStored = 0

    /// - Parameter afterPull: called at the end of every run that pulled ops of other
    ///   devices, after they were stored and the activity was updated, before the run
    ///   counts as finished. It inherits cancellation and, if interrupted, runs again after
    ///   the next successful exchange even if the cursor is current. `LiveRepository` repairs a series
    ///   that stands on a recorded date there (issue #223). It may write to the store and
    ///   call ``trigger(_:)``, but must not wait for a run (``sync(manual:)``,
    ///   ``waitUntilIdle()``): that run would wait for this one.
    /// - Parameter versionCheck: reads the server's version before the first exchange after a
    ///   reconnect or a changed server ("The server's version"); the app passes the same
    ///   client as `transport`. `nil` never reads it (tests, previews).
    /// - Parameter ownership: proves after a server restore that a project the account had shared is
    ///   still its own ("Shared projects after a restore"); the same client again. Without it, and
    ///   for an account that encrypts, such a project stays withheld.
    public init(
        store: any LocalStore,
        transport: any SyncTransport,
        versionCheck: (any ServerVersionCheck)? = nil,
        ownership: (any ProjectOwnershipSource)? = nil,
        clock: SyncEngineClock = .system,
        configuration: SyncEngineConfiguration = SyncEngineConfiguration(),
        afterPull: (@Sendable (SyncRunReport) async -> Void)? = nil
    ) {
        self.store = store
        self.transport = transport
        self.versionCheck = versionCheck
        self.ownership = ownership.map { OwnershipCheck(store: store, source: $0) }
        self.clock = clock
        self.configuration = configuration
        self.afterPull = afterPull
    }

    // MARK: - Status

    /// The current activity, then every change.
    public nonisolated func activity() -> AsyncStream<SyncActivity> {
        broadcast.stream()
    }

    /// The current activity.
    public nonisolated var currentActivity: SyncActivity {
        broadcast.value
    }

    /// What others changed on shared tasks, per exchange that pulled such a change (issue
    /// #159, ``TeamSignal``): the signals of every exchange after the call. Never from a
    /// first copy or a new member's catch-up pages.
    public nonisolated func teamSignals() -> AsyncStream<[TeamSignal]> {
        signals.stream()
    }

    /// Diagnostics of recent runs, oldest first, without repeats; at most 100.
    public func diagnostics() -> [SyncDiagnostic] {
        recentDiagnostics
    }

    /// This installation's sync device ID (`device` in every exchange), which the
    /// live-updates stream names as well (`GET /api/v1/sync/events?device=<id>`).
    public nonisolated func deviceID() async throws -> String {
        try await store.syncCheckpoint().deviceID
    }

    // MARK: - Running

    /// Runs the client loop and returns its report. Joins a run that has not started yet;
    /// otherwise queues a run after the current one.
    ///
    /// - Parameter manual: `true` (the default) for the user's own request (pull to refresh,
    ///   ⌘R, Sync Now, Retry): it is sent even before the server's `Retry-After` has passed.
    ///   A run the app starts itself passes `false` (the background flush and refresh, a
    ///   change from Siri, a Shortcut or a widget, a notification's action, docs/architecture.md,
    ///   "Error taxonomy"): before the server's time it sends nothing and reports
    ///   ``SyncRunReport/Outcome/skipped``, and the retry armed for that time sends the
    ///   changes.
    /// - Returns: the report of this run. ``SyncRunReport/Outcome/yielded`` says that work is
    ///   left; ``waitUntilIdle()`` also waits for the run queued after it.
    ///
    /// The caller owns the run while it waits (audit R3). When its task is cancelled it gives
    /// the run up at once; a run nobody else owns then stops (``SyncRunReport/Outcome/cancelled``,
    /// see "Who a run is for"), otherwise the call returns when the run ends. A caller that is
    /// cancelled already asks for nothing.
    @discardableResult
    public func sync(manual: Bool = true) async -> SyncRunReport {
        guard !Task.isCancelled else { return SyncRunReport(outcome: .cancelled) }
        continuationsStopped = false
        let caller = UUID()
        let run = enqueueRun(cursorHint: nil, manual: manual, claims: [.caller(caller, follows: false)])
        return await wait(for: run, as: caller)
    }

    /// Runs like ``sync(manual:)``, then stays with the rest of a yielded run: the runs the
    /// engine queues after it, at most ``SyncEngineConfiguration/maximumContinuations`` (with
    /// automatic sync only), which belong to this caller from the moment they are queued. They
    /// go on after ``cancelScheduledRuns()`` while the caller waits, and stop with it when its
    /// task is cancelled (audit R3). For work that has only the time it was given: the
    /// background refresh and flush, a notification's action, a series action.
    ///
    /// - Returns: the report of the last run it waited for; ``SyncRunReport/Outcome/yielded``
    ///   when work is still left once the continuations are used up.
    @discardableResult
    public func syncFollowingContinuations(manual: Bool = true) async -> SyncRunReport {
        guard !Task.isCancelled else { return SyncRunReport(outcome: .cancelled) }
        continuationsStopped = false
        let caller = UUID()
        // What it still owns when it stops waiting (a continuation it does not wait for) is
        // given up; a run nobody else owns then stops.
        defer { owners.withdraw(caller) }
        var observed = enqueueRun(cursorHint: nil, manual: manual, claims: [.caller(caller, follows: true)])
        var report = await wait(for: observed, as: caller)
        // The run queued after a yielded one is the newest (`tail`) and carries this caller
        // already; a run somebody queued meanwhile is joined like any run that has not ended.
        for _ in 0..<configuration.maximumContinuations {
            guard report.outcome == .yielded, !Task.isCancelled, let next = tail, next != observed else { break }
            _ = owners.claim(next.id, [.caller(caller, follows: true)])
            observed = next
            report = await wait(for: next, as: caller)
        }
        return report
    }

    /// Occurrence actions use separate REST routes. If the connection has changed,
    /// let the regular serialized sync check it before preparing an action against
    /// the local series. Never start a parallel probe or bypass Retry-After.
    package func checkConnectionForOccurrence() async throws {
        guard versionCheck != nil else { return }
        if case .due = serverCheck {
            let report = await syncFollowingContinuations(manual: false)
            try Task.checkCancellation()
            guard report.outcome == .completed else {
                throw currentActivity.lastError ?? AppError.timeout()
            }
        }
        try requireCheckedConnection()
    }

    /// A reconnect while reading the series invalidates the prepared request.
    package func requireCheckedConnection() throws {
        try Task.checkCancellation()
        guard versionCheck != nil else { return }
        switch serverCheck {
        case .passed: return
        case let .refused(error): throw error
        case let .due(previous): throw previous ?? currentActivity.lastError ?? AppError.timeout()
        }
    }

    /// A recurrence action needs a complete pull before it can interpret a missing record.
    /// Join the bounded follow-up work without issuing another manual request (which would
    /// reset the allowance and bypass Retry-After). A depleted allowance is not offline.
    /// The action owns the follow-up runs (``syncFollowingContinuations(manual:)``): the end
    /// of a background task elsewhere does not cut them off.
    ///
    /// The client never repeats a request with changes (issue #81). So when one got no answer, one
    /// more run follows after the usual backoff, and that run checks the server again first.
    @discardableResult
    package func syncForOccurrence() async throws -> SyncRunReport.Outcome {
        var report = await syncFollowingContinuations()
        if report.opsSent > 0, case let .stopped(error) = report.outcome, Self.lostContact(error),
            let delay = configuration.retry.delay(
                after: error, attempt: 1, safeToRetry: true, jitter: configuration.jitter())
        {
            try await clock.sleep(delay)
            report = await syncFollowingContinuations()
        }
        let outcome = report.outcome
        try Task.checkCancellation()
        if outcome == .yielded { throw currentActivity.lastError ?? AppError.timeout() }
        return outcome
    }

    /// Waits for `run` as `caller`. When the caller's task is cancelled it gives up its runs
    /// at once, from the cancelling thread (a run left without an owner is cancelled), and
    /// returns when the run ends.
    private func wait(for run: RunHandle, as caller: UUID) async -> SyncRunReport {
        let owners = owners
        return await withTaskCancellationHandler {
            await run.task.value
        } onCancel: {
            owners.withdraw(caller)
        }
    }

    /// Reports a reason to sync; returns at once.
    public func trigger(_ trigger: SyncTrigger) {
        continuationsStopped = false
        // A reconnect: also while the server's Retry-After holds the run itself back.
        if trigger == .networkAvailable { serverCheckIsDue() }
        if trigger != .manual, deferredForServerRetryHint() { return }
        switch trigger {
        case .localChange:
            guard configuration.automaticSync else { return }
            scheduleDebounced()
        case .networkAvailable:
            retryTask?.cancel()
            retryTask = nil
            consecutiveFailures = 0
            _ = enqueueRun(cursorHint: nil)
        case let .pushHint(cursor):
            _ = enqueueRun(cursorHint: cursor)
        case .launch, .foreground, .periodic, .manual:
            _ = enqueueRun(cursorHint: nil, manual: trigger == .manual)
        }
    }

    /// Clears the last error, the backoff and the server's `Retry-After`, also the one kept
    /// for the next launch (the "Retry" action, before ``sync(manual:)``). A server found
    /// below the supported version is asked for its version again (issue #31).
    public func resetFailures() async {
        if case .refused = serverCheck { serverCheckIsDue() }
        consecutiveFailures = 0
        continuationsStopped = false
        blockedReleases = 0
        releaseNotBefore = nil
        // Retry is the user's answer to the hint, wherever it was read from.
        restoredServerRetryHint = true
        clearServerRetryHint()
        retryTask?.cancel()
        retryTask = nil
        broadcast.update { activity in
            activity.lastError = nil
            activity.lastRefusal = nil
            activity.isOffline = false
        }
        await storeServerRetryHint()
    }

    /// Waits until no run is queued or running and no debounced run is pending. Backoff
    /// retries that are still sleeping are not waited for. It watches and owns nothing; a
    /// cancelled waiter stops after the run it was waiting for.
    public func waitUntilIdle() async {
        while !Task.isCancelled {
            if let debounce {
                await debounce.task.value
                continue
            }
            guard let current = tail else { return }
            _ = await current.task.value
            if debounce == nil, tail == current { return }
        }
    }

    /// Waits for the runs queued or running now, without asking for one or owning any.
    package func waitForCurrentRuns() async {
        if let tail { _ = await tail.task.value }
    }

    /// Stops what the engine would run by itself (sign-out, the end of background time):
    /// pending debounce and retry timers, the runs that would follow a yielded one, and the
    /// runs it queued or started for its own reasons (audit R3). Such a run that no caller
    /// waits for stops at its next safe point: its request on the wire is cancelled, a
    /// transaction it started commits, no further page is fetched, and one that has not
    /// started never sends. A run a caller still waits for goes on, and so does the rest of
    /// a yielded run that a caller follows (``syncFollowingContinuations(manual:)``).
    public func cancelScheduledRuns() {
        debounce?.task.cancel()
        debounce = nil
        retryTask?.cancel()
        retryTask = nil
        continuationsStopped = true
        owners.releaseEngine()
    }

    /// Holds automatic runs back, or lets them start again (issue #81). An exchange withdraws
    /// the offer an open review of blocked changes stands for, so while one is open nothing
    /// syncs that the user did not ask for: no trigger but ``SyncTrigger/manual``, no edit
    /// timer, retry or rest of a yielded run, and no ``sync(manual:)`` with `false`, which
    /// reports ``SyncRunReport/Outcome/skipped``. A run on its way that no caller waits for
    /// stops as in ``cancelScheduledRuns()``. The user's own request runs as always.
    ///
    /// Letting them start again queues one run at once if any was kept back or stopped,
    /// unless a request of the user's own has started since.
    package func setAutomaticRunsHeld(_ isHeld: Bool) {
        guard isHeld != automaticRunsAreHeld else { return }
        automaticRunsAreHeld = isHeld
        if isHeld {
            // Timers go on: the runs they start are kept back like any other.
            if owners.releaseEngine() { heldRunIsDue = true }
        } else if heldRunIsDue {
            heldRunIsDue = false
            trigger(.periodic)
        }
    }

    /// The callers of the run queued now and whether the engine wants it itself (tests).
    func queuedRunOwners() -> (callers: Int, engine: Bool)? {
        queued.flatMap { owners.owners(of: $0.handle.id) }
    }

    /// Queues a run with `claims` as its owners (and the followers of `followersOf`), or
    /// adds them to the run queued already, which then sees everything up to now. A queued
    /// run that was abandoned meanwhile is not joined: a new one is queued after it.
    private func enqueueRun(
        cursorHint: Int64?, manual: Bool = false, continuation: Bool = false,
        claims: [SyncRunOwners.Claim] = [.engine], followersOf source: UUID? = nil
    ) -> RunHandle {
        if let queued, owners.claim(queued.handle.id, claims, followersOf: source) {
            // A run that has not started will see everything up to now.
            if queued.cursorHint != nil, cursorHint == nil { self.queued?.cursorHint = nil }
            if manual { self.queued?.manual = true }
            // Somebody else asked for it too: no longer only the rest of a yielded run.
            if !continuation { self.queued?.continuation = false }
            return queued.handle
        }
        let previous = tail
        let id = UUID()
        let task = Task<SyncRunReport, Never> {
            _ = await previous?.task.value
            return await self.performRun(id)
        }
        // Before the run can start: it needs this actor, which is busy until we return.
        owners.register(id, task: task, claims: claims, followersOf: source)
        let handle = RunHandle(id: id, task: task)
        tail = handle
        queued = QueuedRun(handle: handle, cursorHint: cursorHint, manual: manual, continuation: continuation)
        return handle
    }

    private func scheduleDebounced() {
        let now = clock.now()
        let first = debounce?.firstRequest ?? now
        let deadline = min(
            now.addingTimeInterval(configuration.localChangeDelay),
            first.addingTimeInterval(configuration.localChangeMaximumDelay))
        debounce?.task.cancel()
        let id = UUID()
        let sleep = clock.sleep
        let delay = max(0, deadline.timeIntervalSince(now))
        let task = Task {
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self.fireDebounce(id)
        }
        debounce = (id, task, first)
    }

    private func fireDebounce(_ id: UUID) async {
        guard debounce?.id == id else { return }
        debounce = nil
        if deferredForServerRetryHint() { return }
        _ = await enqueueRun(cursorHint: nil).task.value
    }

    private func performRun(_ id: UUID) async -> SyncRunReport {
        defer { owners.finished(id) }
        await restoreServerRetryHint()
        if Task.isCancelled {
            // Abandoned before it started (audit R3): nobody wants it any more.
            if queued?.handle.id == id { queued = nil }
            return endWithoutExchange(.cancelled)
        }
        var hint: Int64?
        var manual = false
        if let run = queued, run.handle.id == id {
            hint = run.cursorHint
            manual = run.manual
            queued = nil
            // Only the rest of a yielded run counts against the continuations allowed in a
            // row; one stopped by cancelScheduledRuns() was abandoned unless a caller follows it.
            if !run.continuation { continuations = 0 }
            if manual {
                // It covers what was kept back until now.
                heldRunIsDue = false
            } else if automaticRunsAreHeld {
                heldRunIsDue = true
                return endWithoutExchange(.skipped)
            }
            // A preceding exchange may have received a 429 after this run was queued.
            if !run.manual, deferredForServerRetryHint() { return endWithoutExchange(.skipped) }
        }
        if let hint, await isAlreadyAt(hint) {
            return endWithoutExchange(.skipped)
        }
        broadcast.update { $0.isSyncing = true }
        // A successful manual upload can beat the edit timer. Retire only the timer
        // present before the run, never one armed during an await or needed after failure.
        let editTimer = manual ? debounce?.id : nil
        let connection = DroppedConnection()
        let (report, refusal) = await DroppedConnection.$observer.withValue(connection) {
            await runLoop(manual: manual)
        }
        if let editTimer, report.outcome == .completed, report.opsSent > 0, debounce?.id == editTimer {
            debounce?.task.cancel()
            debounce = nil
        }
        // Abandoned on the way (audit R3): what it stored is kept, nothing is armed for it.
        record(
            report, refusal: refusal, run: id, connectionDropped: connection.endedLastRequest,
            abandoned: Task.isCancelled)
        await storeServerRetryHint()
        if let afterPull, report.opsPulled > 0 || (interruptedAfterPull && report.outcome == .completed) {
            // Repairs can ask the server for occurrence dates. They share the run's
            // lifetime even though the transaction that advanced the cursor has ended.
            await afterPull(report)
            interruptedAfterPull = Task.isCancelled
        }
        return report
    }

    /// A run that sends nothing. The status stops saying syncing, which a yielded run left
    /// on for the run queued after it.
    private func endWithoutExchange(_ outcome: SyncRunReport.Outcome) -> SyncRunReport {
        broadcast.update { $0.isSyncing = false }
        return SyncRunReport(outcome: outcome)
    }

    /// Queues the rest of the yielded run `id`, at most ``SyncEngineConfiguration/maximumContinuations``
    /// in a row; `true` when it did. Not before the server's `Retry-After`: the queued run is
    /// automatic. It belongs to the callers that follow run `id` and, unless
    /// ``cancelScheduledRuns()`` stopped the continuations, to the engine (audit R3).
    private func queueContinuation(after id: UUID) -> Bool {
        guard configuration.automaticSync, !continuationsStopped || owners.isFollowed(id),
            continuations < configuration.maximumContinuations
        else { return false }
        continuations += 1
        _ = enqueueRun(
            cursorHint: nil, continuation: true, claims: continuationsStopped ? [] : [.engine], followersOf: id)
        return true
    }

    /// `true` when the stored cursor has reached `cursor` and nothing waits to be sent
    /// ("on an `ops` event the client compares the cursor with its stored one and runs
    /// an exchange only when it is newer", docs/sync.md, "Live updates").
    private func isAlreadyAt(_ cursor: Int64) async -> Bool {
        guard let stored = try? await store.syncCheckpoint().cursor, stored >= cursor,
            let sendable = try? await store.pendingOps(.sendable, limit: 1)
        else { return false }
        return sendable.isEmpty
    }

    /// Takes in how run `id` ended. For a run its owners gave up (`abandoned`, audit R3) the
    /// status, the server's `Retry-After` and what it stored are kept, but nothing is armed:
    /// no retry and no continuation run without an owner; the next trigger runs.
    /// `connectionDropped` says how the run's last request ended ("A dropped connection").
    private func record(
        _ report: SyncRunReport, refusal: OpenTodoErrorCode?, run id: UUID, connectionDropped: Bool, abandoned: Bool
    ) {
        for diagnostic in report.diagnostics where !recentDiagnostics.contains(diagnostic) {
            recentDiagnostics.append(diagnostic)
        }
        recentDiagnostics = Array(recentDiagnostics.suffix(100))
        switch report.outcome {
        case .completed:
            // Nothing sendable is left, so nobody needs the proofs. They would only pile up.
            unpostedAttempts = [:]
            consecutiveFailures = 0
            clearServerRetryHint()
            retryTask?.cancel()
            retryTask = nil
            broadcast.update { activity in
                activity = SyncActivity()
            }
        case .yielded:
            // A manual page can succeed during Retry-After. The remaining pages are
            // automatic, so preserve the deadline (also on disk) and its wake-up.
            if deferredForServerRetryHint(arming: !abandoned) {
                broadcast.update { $0.isSyncing = false }
                return
            }
            consecutiveFailures = 0
            retryTask?.cancel()
            retryTask = nil
            let continues = !abandoned && queueContinuation(after: id)
            broadcast.update { activity in
                activity = SyncActivity(isSyncing: continues)
            }
        case .stalled:
            // The server's answers do not move: nothing retries them by a timer (the
            // retry policy never retries `contract`); the next trigger runs again.
            consecutiveFailures += 1
            broadcast.update { activity in
                activity.isSyncing = false
                activity.isOffline = false
                activity.lastError = .contract()
                activity.lastRefusal = nil
            }
        case let .stopped(error):
            consecutiveFailures += 1
            // The next exchange is a reconnect: the server may have been replaced meanwhile.
            if Self.lostContact(error) { serverCheckIsDue() }
            broadcast.update { activity in
                activity.isSyncing = false
                activity.isOffline = Self.meansOffline(error)
                activity.lastError = error
                activity.lastRefusal = refusal
            }
            if case let .rateLimited(retryAfter?) = error {
                let wait = min(retryAfter, Self.maximumServerRetryHint)
                holdAutomaticRuns(for: wait, retryAfter: wait)
            }
            guard !abandoned else { return }
            // Nothing else says when a dropped connection works again: it has a timeout's backoff.
            scheduleRetry(after: error == .offline && connectionDropped ? .timeout() : error)
            // A hint longer than the policy waits for itself still gets its one retry, but
            // not once the policy has given up: the next trigger after the hint runs then.
            if consecutiveFailures < configuration.retry.maximumAttempts {
                _ = deferredForServerRetryHint()
            }
        case .skipped, .localStoreFailure, .credentialsUnavailable, .transferPaused, .cancelled:
            broadcast.update { $0.isSyncing = false }
        }
    }

    private func scheduleRetry(after error: AppError) {
        guard configuration.automaticSync else { return }
        // RetryPolicy obeys `Retry-After` when present ("obey `Retry-After` when present",
        // docs/build-a-client.md, "Classify what came back") and never retries `offline`.
        guard
            let delay = configuration.retry.delay(
                after: error, attempt: consecutiveFailures, safeToRetry: true, jitter: configuration.jitter())
        else { return }
        retryTask?.cancel()
        let sleep = clock.sleep
        retryTask = Task {
            do {
                try await sleep(delay)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.retryNow()
        }
    }

    private func retryNow() {
        retryTask = nil
        // A manual refresh may have extended the wait since this timer was armed.
        if deferredForServerRetryHint() { return }
        _ = enqueueRun(cursorHint: nil)
    }

    /// The longest `Retry-After` the engine keeps automatic triggers back for. A longer
    /// hint (a misconfigured proxy) must not stop sync for the whole session.
    static let maximumServerRetryHint: TimeInterval = 3_600

    /// The key of the hint kept for the next launch in `sync_meta`.
    static let serverRetryHintKey = "server_retry_hint"

    /// `true` while the server's `Retry-After` has not passed (issue #31): the poll, a
    /// wake-up, the network path or a local change would only be refused again and could
    /// prolong the limit. The trigger is not lost: a retry is armed for the time the server
    /// named, unless one is already waiting. The ops stay pending with their IDs. With
    /// `arming` set to `false` (a run its owners gave up) nothing is armed: the next trigger
    /// after the time arms it.
    private func deferredForServerRetryHint(arming: Bool = true) -> Bool {
        guard let hint = serverRetryHint else { return false }
        let wait = Self.seconds(hint.deadline - clock.monotonicNow())
        guard wait > 0 else {
            clearServerRetryHint()
            return false
        }
        guard arming, configuration.automaticSync, retryTask == nil else { return true }
        let sleep = clock.sleep
        retryTask = Task {
            do {
                try await sleep(wait)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self.retryNow()
        }
        return true
    }

    /// Holds automatic runs back for `wait` seconds of the server's `retryAfter`.
    private func holdAutomaticRuns(for wait: TimeInterval, retryAfter: TimeInterval) {
        serverRetryHintVersion += 1
        serverRetryHint = ServerRetryHint(
            deadline: clock.monotonicNow().advanced(by: .seconds(wait)),
            stored: StoredServerRetryHint(notBefore: clock.now().addingTimeInterval(wait), retryAfter: retryAfter))
    }

    private func clearServerRetryHint() {
        serverRetryHintVersion += 1
        serverRetryHint = nil
    }

    /// Reads the hint an earlier launch stored, once per engine. The wait left is what the
    /// wall clock says, but never more than the server's `Retry-After`: a clock set back
    /// since then does not stretch it (and the hint is stored again with that end, so a
    /// second launch does not start it over).
    private func restoreServerRetryHint() async {
        guard !restoredServerRetryHint else { return }
        restoredServerRetryHint = true
        let version = serverRetryHintVersion
        let key = Self.serverRetryHintKey
        let store = store
        let data: Data?
        do {
            // Read once per engine: a run abandoned meanwhile must not lose it (audit R3).
            data = try await Task { try await store.read { tx in try tx.syncMetadata(key) } }.value
        } catch {
            return
        }
        let stored = data.flatMap { try? JSONDecoder().decode(StoredServerRetryHint.self, from: $0) }
        // A newer answer or Retry took its place meanwhile.
        guard serverRetryHintVersion == version else { return }
        storedServerRetryHint = stored
        // A value that does not decode is replaced by the next write.
        storedServerRetryHintIsKnown = data == nil || stored != nil
        guard let stored else { return }
        let wait = min(max(0, stored.notBefore.timeIntervalSince(clock.now())), stored.retryAfter)
        guard wait > 0 else { return }
        holdAutomaticRuns(for: wait, retryAfter: stored.retryAfter)
        await storeServerRetryHint()
    }

    /// Keeps ``serverRetryHint`` for the next launch, after the writes before it.
    private func storeServerRetryHint() async {
        let previous = serverRetryHintWrite
        if previous == nil, storedServerRetryHintIsKnown, serverRetryHint?.stored == storedServerRetryHint { return }
        let write = Task {
            await previous?.value
            await self.writeServerRetryHint()
        }
        serverRetryHintWrite = write
        await write.value
        if serverRetryHintWrite == write { serverRetryHintWrite = nil }
    }

    private func writeServerRetryHint() async {
        let hint = serverRetryHint?.stored
        guard !storedServerRetryHintIsKnown || hint != storedServerRetryHint else { return }
        storedServerRetryHint = hint
        storedServerRetryHintIsKnown = true
        let key = Self.serverRetryHintKey
        let data = hint.flatMap { try? JSONEncoder().encode($0) }
        do {
            try await store.write { tx in try tx.setSyncMetadata(data, for: key) }
        } catch {
            // Only the next launch misses it; the next write tries again.
            storedServerRetryHintIsKnown = false
        }
    }

    /// A duration in seconds.
    private static func seconds(_ duration: Duration) -> TimeInterval {
        let (seconds, attoseconds) = duration.components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }

    /// Offline for the status: the server cannot be reached at all.
    static func meansOffline(_ error: AppError) -> Bool {
        switch error {
        case .offline, .tunnelUnavailable, .timeout: true
        default: false
        }
    }

    // MARK: - The server's version

    /// A failure after which the next exchange is a reconnect (issue #31): the request did
    /// not reach the server, or the server behind the address did not answer itself (an
    /// update restarts it). Not `rateLimited`: the server answered.
    static func lostContact(_ error: AppError) -> Bool {
        switch error {
        case .offline, .certificate, .tunnelUnavailable, .timeout, .server: true
        default: false
        }
    }

    /// The server's version must be read before the next exchange (a reconnect, a restore,
    /// Retry after a refusal).
    private func serverCheckIsDue() {
        serverCheckEpoch += 1
        switch serverCheck {
        case .passed: serverCheck = .due(previousRefusal: nil)
        case let .refused(error): serverCheck = .due(previousRefusal: error)
        case .due: break
        }
    }

    /// Reads the server's version when it is due (issue #31, "The server's version"):
    /// `nil` when the run may exchange, otherwise how it ends. Nothing has been planned
    /// yet, so a run it stops leaves every op as it was.
    private func checkServerIfDue(manual: Bool) async -> SyncRunReport.Outcome? {
        guard let versionCheck else { return nil }
        // The refusal a check that reads nothing new leaves in place.
        let refused: AppError?
        switch serverCheck {
        case .passed:
            return nil
        case let .refused(error):
            // Known below the minimum: automatic runs neither send nor ask again.
            guard manual else { return .stopped(error) }
            refused = error
        case let .due(previousRefusal):
            refused = previousRefusal
        }
        let epoch = serverCheckEpoch
        let verdict: ServerCheck
        do {
            _ = try await versionCheck.checkServerVersion()
            verdict = .passed
        } catch let error as AppError where Self.isBelowMinimum(error) {
            verdict = .refused(error)
        } catch let error as AppError where error.isTransient {
            // The exchange could not get through either: nothing is sent, the check stays
            // due, and the run ends as an exchange would (backoff, `Retry-After`).
            return .stopped(error)
        } catch let error as AppError where error.requiresSignIn {
            // As before: the exchange meets the same sign-in and keeps its ops failed for it
            // ("Sign in again", Retry). The version is read once the sign-in works. A server
            // known to be too old gets nothing on the way.
            return refused == nil ? nil : .stopped(error)
        } catch is CancellationError {
            return .cancelled
        } catch is AppError, is OpenTodoRefusal {
            // An answer without a readable version (a challenge or an HTML page in front of
            // the health route, a refusal of the route): an unknown version, as at sign-in,
            // and the exchange's own answer decides. A server known to be too old stays so.
            verdict = refused.map(ServerCheck.refused) ?? .passed
        } catch {
            // The `AuthProvider` could not produce credentials: nothing was sent.
            return .credentialsUnavailable
        }
        // Only a result for the current connection may be reused.
        if serverCheckEpoch == epoch { serverCheck = verdict }
        if case let .refused(error) = verdict { return .stopped(error) }
        // Abandoned while the version was read: nothing is planned or sent.
        return Task.isCancelled ? .cancelled : nil
    }

    /// `true` for the check's verdict on the version: below the supported minimum, or no
    /// health route at all (``OpenTodoClient/health()``).
    private static func isBelowMinimum(_ error: AppError) -> Bool {
        guard case let .contract(serverVersion, minimumVersion) = error else { return false }
        return serverVersion != nil || minimumVersion != nil
    }

    // MARK: - The client loop

    /// A store transaction of the run that its cancellation does not interrupt (audit R3):
    /// once started it commits, so a batch marked sent or an answer the server gave is
    /// stored whole (the app's store, GRDB, would roll a cancelled task's write back and the
    /// answer would be lost). The loop checks for cancellation between the steps.
    private func commit<R: Sendable>(
        _ body: @escaping @Sendable (any LocalStoreTransaction) throws -> R
    ) async throws -> R {
        let store = store
        return try await Task { try await store.write(body) }.value
    }

    /// - Parameter manual: the user's own request, which reads the version of a server
    ///   found below the supported one again.
    private func runLoop(manual: Bool) async -> (SyncRunReport, OpenTodoErrorCode?) {
        var report = SyncRunReport()
        var opLimit = configuration.opsPerRequest
        var byteLimit = configuration.bytesPerRequest
        var pullOnly = false
        var refreshed = false
        // An answer of this run named the server's generation.
        var hasAnswer = false
        #if canImport(CryptoKit)
        let encrypted = transport as? any MembershipAwareTransport
        let session = await encrypted?.sessionID
        var observation: MembershipObservation?
        let checksAccess = encrypted != nil
        let isSubmitted = encrypted is any SubmissionCheckingTransport
        #else
        let checksAccess = false
        let isSubmitted = false
        #endif
        // Issue #81, "Shared projects after a restore".
        var asksOwnership = true
        var proven: ProvenProjects?
        var readsAnchors = true
        var anchors: ProjectAnchors?
        var restampRounds = 0
        // Held ops are released once per run, so a block that is still there stops it.
        var mayRelease = releaseNotBefore.map { clock.monotonicNow() >= $0 } ?? true
        var released = false
        var progress = RunProgress()
        for exchange in 1...configuration.maximumExchangesPerRun {
            if Task.isCancelled {
                report.outcome = .cancelled
                return (report, nil)
            }
            // Before anything is planned: a run it stops leaves the outbox as it was.
            let connection = serverCheckEpoch
            let stop = await checkServerIfDue(manual: manual)
            guard versionCheck == nil || connection == serverCheckEpoch else {
                // A reconnect already queued a fresh run. Never send on its connection
                // using a verdict (or a retry deadline) for the previous one.
                report.outcome = .skipped
                return (report, nil)
            }
            if let stop {
                report.outcome = stop
                return (report, nil)
            }
            if asksOwnership, let ownership {
                asksOwnership = false
                do {
                    proven = try await ownership.proven()
                } catch is CancellationError {
                    report.outcome = .cancelled
                    return (report, nil)
                } catch let error as AppError {
                    report.outcome = .stopped(error)
                    return (report, nil)
                } catch {
                    report.outcome = .localStoreFailure
                    return (report, nil)
                }
            }
            let plan: ExchangePlan
            do {
                let limit = opLimit
                let bytes = byteLimit
                let zone = configuration.timeZone()
                let now = clock.now()
                let refreshing = pullOnly
                let pulled = hasAnswer
                plan = try await commit { tx in
                    try ExchangePlan.prepare(
                        in: tx, opLimit: limit, byteLimit: bytes, timeZone: zone, now: now, pullOnly: refreshing,
                        pulled: pulled, isFirst: !pulled && !checksAccess, isSubmitted: isSubmitted)
                }
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
            if Task.isCancelled {
                // Abandoned while the batch was planned: it waits in the outbox with its IDs.
                report.outcome = .cancelled
                return (report, nil)
            }
            guard versionCheck == nil || connection == serverCheckEpoch else {
                // The store suspended the actor. A later run reuses the same op IDs.
                report.outcome = .skipped
                return (report, nil)
            }
            report.diagnostics += plan.caughtUp + plan.unsendable
            report.opsSent += plan.sent.count

            let response: SyncResponse
            do {
                #if canImport(CryptoKit)
                let record: @Sendable () async throws -> Void = { [store, clock] in
                    try await store.write { tx in
                        if plan.guardedDeletion {
                            try GuardedDeletions.submit(plan.sent, at: clock.now(), in: tx)
                        }
                        if plan.hasUnsentMoves { try UnsentMoves.submit(plan.sent, in: tx) }
                    }
                }
                let submission = SyncSubmission(
                    guardedDeletion: plan.guardedDeletion,
                    check: plan.guardedDeletion || plan.hasUnsentMoves ? record : nil)
                if !plan.sent.isEmpty, let live = encrypted as? any SubmissionCheckingTransport, let session {
                    do {
                        response = try await live.exchange(
                            plan.request, observation: observation, session: session, submission: submission)
                    } catch {
                        if plan.guardedDeletion, !submission.wasSubmitted {
                            try await store.write { try GuardedDeletions.notDelivered(plan.sent, in: $0) }
                        }
                        // Explicit preflight refusals are counted by the handlers below.
                        if !submission.wasSubmitted, !(error is SyncPreflightError),
                            !(error is EncryptedExchange.Failure)
                        {
                            recordUnposted(plan.sent)
                            report.opsSent -= plan.sent.count
                        }
                        throw error
                    }
                } else {
                    if plan.guardedDeletion { try await submission.submit() }
                    if let encrypted, let session {
                        response = try await encrypted.exchange(
                            plan.request, observation: observation, session: session)
                    } else {
                        response = try await transport.exchange(plan.request)
                    }
                }
                #else
                response = try await transport.exchange(plan.request)
                #endif
            } catch SyncPreflightError.supersededOversizedText, SyncPreflightError.withdrawn {
                // A newer edit replaced text that could never fit after encryption, or the user
                // discarded a move in another session (issue #81).
                // Nothing was submitted. Replan against the remaining outbox.
                recordUnposted(plan.sent)
                report.opsSent -= plan.sent.count
                continue
            } catch SyncPreflightError.refreshMemberships {
                recordUnposted(plan.sent)
                report.opsSent -= plan.sent.count
                // Retry a blocked upload only once. An answer without memberships
                // cannot authorize disclosure or trigger an endless pull loop.
                guard !refreshed, !plan.sent.isEmpty else {
                    report.outcome = .stopped(.contract())
                    return (report, nil)
                }
                pullOnly = true
                refreshed = true
                continue
            } catch SyncPreflightError.bodyTooLarge {
                // Nothing went on the wire. Replan in outbox order, even when all
                // ops belong to a single entity (which ignores the soft op limit).
                recordUnposted(plan.sent)
                report.opsSent -= plan.sent.count
                #if canImport(CryptoKit)
                if plan.guardedDeletion {
                    guard await withdrawRefusedTree(plan.sent) else {
                        report.outcome = .localStoreFailure
                        return (report, nil)
                    }
                    continue
                }
                #endif
                guard plan.sent.count > 1 else {
                    report.outcome = .stopped(.contract())
                    return (report, nil)
                }
                let estimate = plan.sent.reduce(0) { $0 + OutboxBatchPlanner.estimatedBytes($1) }
                byteLimit = max(1, estimate / 2)
                continue
            } catch let error as AppError {
                // Not a verdict on the ops: kept as failed and held until an exchange succeeds.
                if HeldOps.holds(error), !(await hold(plan.sent, error: error)) {
                    report.outcome = .localStoreFailure
                    return (report, nil)
                }
                report.outcome = .stopped(error)
                return (report, nil)
            } catch let refusal as OpenTodoRefusal {
                report.diagnostics.append(.refusedRequest(statusCode: refusal.statusCode, code: refusal.code))
                #if canImport(CryptoKit)
                // Splitting the tree would send part of a deletion without its guard.
                if plan.guardedDeletion, refusal.statusCode == 413 || refusal.code == .invalidOp {
                    guard await withdrawRefusedTree(plan.sent) else {
                        report.outcome = .localStoreFailure
                        return (report, nil)
                    }
                    continue
                }
                #endif
                let entities = Set(plan.sent.map(\.entity)).count
                if refusal.statusCode == 413 || refusal.code == .invalidOp, entities > 1 {
                    // "HTTP 413 `too_large`: Split the batch"; a 400 `invalid_op` is
                    // narrowed down the same way, so one bad entity does not hold the rest.
                    opLimit = max(1, plan.sent.count / 2)
                    continue
                }
                let error = Self.appError(for: refusal)
                // A rejected token says nothing about the ops: held until the sign-in works.
                // Every other refusal is the server's answer to this request: failed for good.
                let kept =
                    error.requiresSignIn
                    ? await hold(plan.sent, error: error) : await markFailed(plan.sent, error: error)
                guard kept else {
                    report.outcome = .localStoreFailure
                    return (report, nil)
                }
                if refusal.statusCode == 413 || refusal.code == .invalidOp {
                    // One entity the server will not take: kept as failed, the rest goes on.
                    continue
                }
                report.outcome = .stopped(error)
                return (report, refusal.code)
            } catch is CancellationError {
                report.outcome = .cancelled
                return (report, nil)
            } catch {
                #if canImport(CryptoKit)
                if let failure = error as? EncryptedExchange.Failure {
                    // Only a reply failure follows a POST. Neither an outgoing refusal
                    // nor an unreadable reply may acknowledge the planned operations.
                    if failure != .invalidResponse {
                        recordUnposted(plan.sent)
                        report.opsSent -= plan.sent.count
                    }
                    // A change queued before encryption can block every upload. Receive
                    // current permissions and remote changes without sending any part
                    // of the batch. Replan once after the last page so the session
                    // still reports the pause if the old change remains.
                    // A normal pull can itself bring a project back and make its
                    // waiting copies reviewable. Another pull would invalidate
                    // that review and two empty responses would stall the run.
                    let needsScopePull = failure == .unresolvedScope && encrypted != nil && observation == nil
                    if failure == .unsupportedWrite || needsScopePull,
                        !refreshed, !plan.sent.isEmpty
                    {
                        pullOnly = true
                        refreshed = true
                        continue
                    }
                    report.outcome = .transferPaused
                    return (report, nil)
                }
                #endif
                // The AuthProvider could not produce credentials (a Keychain that cannot be
                // read): nothing was sent and the ops stay pending. Not a rejected token, so
                // no error that asks for a sign-in (issue #387); the next trigger tries again.
                report.outcome = .credentialsUnavailable
                return (report, nil)
            }
            report.exchanges += 1
            hasAnswer = true
            guard plan.accountsForBatch(response) else {
                report.outcome = .stopped(.contract())
                return (report, nil)
            }

            let result: ExchangeResult
            var releasedNow = 0
            do {
                let sent = plan.sent
                let receivedAt = clock.now()
                #if canImport(CryptoKit)
                let membership = encrypted.flatMap { account in
                    response.memberships.map {
                        MembershipObservation(user: account.intentAccount.user, memberships: $0, observedAt: receivedAt)
                    }
                }
                #endif
                let release = mayRelease
                let (proof, evidence) = (proven, anchors)
                let mayRestore = progress.restores < Self.maximumRestoresPerRun
                if plan.isProbe, exchange < configuration.maximumExchangesPerRun {
                    let isRepeated = try await commit { tx in
                        try !Self.namesNewGeneration(response, in: tx) && ExchangeApplier.takesAway(response, in: tx)
                    }
                    if isRepeated { continue }
                }
                // The answer is in: it is stored whole even when the run is abandoned now.
                let applied: AppliedAnswer = try await commit { tx in
                    if let reason = try plan.overtaken(by: response, in: tx) { return .overtaken(reason) }
                    // A second restore within one run is two servers answering in turn, not a
                    // backup: re-emitting every register again would only send it all twice.
                    // Not applied, as if the answer had been lost; the sent ops stay queued.
                    if !mayRestore, try Self.namesNewGeneration(response, in: tx) { return .repeatedRestore }
                    let result = try ExchangeApplier.apply(
                        response, sent: sent, receivedAt: receivedAt, proven: proof, anchors: evidence, in: tx)
                    #if canImport(CryptoKit)
                    if let encrypted {
                        try SharedIntentLedger.reconcile(
                            account: encrypted.intentAccount, observation: membership,
                            restoredAt: result.regenerated ? receivedAt : nil, in: tx)
                    }
                    #endif
                    // The server answered: what blocked the held ops is gone.
                    let released = release && result.temporary == nil ? try HeldOps.release(in: tx) : 0
                    return .stored(result, released: released)
                }
                switch applied {
                case let .stored(stored, released):
                    (result, releasedNow) = (stored, released)
                case let .overtaken(reason):
                    // What this run knows of the server can be older than the store by now.
                    hasAnswer = false
                    refreshed = false
                    progress.startOver(reason)
                    #if canImport(CryptoKit)
                    observation = nil
                    #endif
                    continue
                case .repeatedRestore:
                    report.outcome = .stalled
                    return (report, nil)
                }
                answersStored += 1
                anchors = nil
                // A proof waits for the last page.
                if !result.hasMore || result.regenerated || result.settledOwnership { proven = nil }
                if result.regenerated || result.withheld { asksOwnership = true }
                if result.regenerated { readsAnchors = true }
                #if canImport(CryptoKit)
                observation = result.regenerated || result.hasMore ? nil : membership
                #endif
                pullOnly = pullOnly && result.hasMore
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
            report.opsAcknowledged += result.acknowledged
            report.opsPulled += result.pulled
            report.refused += result.refused
            report.diagnostics += result.diagnostics
            signals.send(result.signals)
            opLimit = configuration.opsPerRequest
            byteLimit = configuration.bytesPerRequest

            if let temporary = result.temporary {
                report.outcome = .stopped(temporary)
                return (report, nil)
            }
            mayRelease = false
            if releasedNow > 0 { released = true }
            if result.restamped > 0 {
                restampRounds += 1
                if restampRounds > 3 {
                    // The server keeps refusing the corrected clock: stop, retry later.
                    report.outcome = .stopped(.contract())
                    return (report, nil)
                }
            }
            progress.record(
                plan, response: response, result: result, settled: Self.settledOps(response, sent: plan.sent),
                released: releasedNow)
            if result.regenerated {
                // A restored server may be another installation: its version is read before
                // the registers are sent again.
                serverCheckIsDue()
                // The old generation's membership pull cannot establish access after a
                // restore. Allow one fresh pull. A second generation change stops this run.
                refreshed = false
                continue
            }
            if result.hasMore {
                // "A page always carries at least one op" and moves the cursor (or is a new
                // catch-up page); a page repeated without either would loop for ever.
                guard !progress.isStalled else {
                    report.outcome = .stalled
                    return (report, nil)
                }
                continue
            }
            if releasedNow > 0 { continue }
            do {
                // Ops that wait behind a held op are not sent, so they do not keep the run going.
                let more = try await commit { tx in try ExchangePlan.hasOpsToSend(in: tx) }
                if !more {
                    // Not with the last request: the answer after a read confirms it.
                    if exchange < configuration.maximumExchangesPerRun, let ownership {
                        if asksOwnership { continue }
                        if readsAnchors {
                            readsAnchors = false
                            anchors = try await ownership.missingAnchors()
                            if anchors != nil { continue }
                        }
                    }
                    if released {
                        blockedReleases = 0
                        releaseNotBefore = nil
                    }
                    report.outcome = .completed
                    return (report, nil)
                }
            } catch {
                report.outcome = .localStoreFailure
                return (report, nil)
            }
            // An exchange that sent nothing may be followed by changes made meanwhile; a
            // second one in a row that settles nothing will not move either.
            guard !progress.isStalled else {
                report.outcome = .stalled
                return (report, nil)
            }
        }
        // The requests are used up without a stall and work is left: the next run goes on
        // from the stored cursor and outbox.
        report.outcome = .yielded
        return (report, nil)
    }

    /// Restores (a changed `generation`) a run applies; a further one stops it as stalled.
    static let maximumRestoresPerRun = 1

    /// `true` when `response` names a generation other than the stored one (docs/sync.md,
    /// "Log generation"; ``ExchangeApplier`` resets for it).
    private static func namesNewGeneration(_ response: SyncResponse, in tx: any LocalStoreTransaction) throws -> Bool {
        guard !response.generation.isEmpty, let stored = try tx.syncCheckpoint().generation else { return false }
        return response.generation != stored
    }

    /// The sent ops the answer settled: acknowledged, refused for good, or kept as failed
    /// (`unknown_field`). Not those to be restamped or retried after a rate limit.
    private static func settledOps(_ response: SyncResponse, sent: [PendingOp]) -> Set<OpID> {
        let answer = ExchangeApplier.Classification(response, sent: sent)
        return Set(answer.acknowledged).union(answer.final.map(\.opID)).union(answer.unknownField)
    }

    /// Notes that the attempt that planned `sent` ended before its request was posted. Call it
    /// only when the transport says so, never after an error a request on the wire can cause.
    ///
    /// `sent` holds the counts from before planning raised them. An op with an earlier attempt
    /// that is not proven unposted stays unproven for good.
    private func recordUnposted(_ sent: [PendingOp]) {
        for op in sent where op.attempts == 0 || unpostedAttempts[op.id] == op.attempts {
            unpostedAttempts[op.id] = op.attempts + 1
        }
    }

    /// Marks the ops of a blocked request failed and holds them (`HeldOps`). Each time ops
    /// were sent and blocked, the next release waits longer.
    private func hold(_ ops: [PendingOp], error: AppError) async -> Bool {
        guard !ops.isEmpty else { return true }
        do {
            try await commit { tx in
                #if canImport(CryptoKit)
                if error == .unauthorized { try GuardedDeletions.notDelivered(ops, in: tx) }
                #endif
                try HeldOps.hold(ops, error: error, in: tx)
            }
        } catch {
            return false
        }
        blockedReleases += 1
        let delay = min(
            configuration.heldRetryMaximumDelay,
            configuration.heldRetryDelay * pow(2, Double(min(blockedReleases - 1, 20))))
        releaseNotBefore = clock.monotonicNow().advanced(by: .seconds(delay))
        return true
    }

    #if canImport(CryptoKit)
    private func withdrawRefusedTree(_ sent: [PendingOp]) async -> Bool {
        do {
            let now = clock.now()
            try await commit { try GuardedDeletions.refused(sent, at: now, in: $0) }
            return true
        } catch {
            return false
        }
    }
    #endif

    private func markFailed(_ ops: [PendingOp], error: AppError) async -> Bool {
        guard !ops.isEmpty else { return true }
        let ids = ops.map(\.id)
        do {
            // The server's verdict on these ops: stored even when the run is abandoned now.
            try await commit { tx in try tx.markOpsFailed(ids, error: error) }
            return true
        } catch {
            return false
        }
    }

    /// The failure recorded for a refused request: `insufficient_scope` and
    /// `token_restricted` (a token that may not sync, server-contract.md "Scopes") are
    /// ``AppError/insufficientScope`` (issue #51); another 401 makes the UI ask for another
    /// token (`unauthorized`). Any other 403 (`forbidden`: "Account or project role does
    /// not allow it", server-contract.md "401 and 403") says nothing against the token, so
    /// it never asks for a sign-in (issue #387): the changes are kept as failed. The code
    /// is kept in ``SyncActivity/lastRefusal``.
    static func appError(for refusal: OpenTodoRefusal) -> AppError {
        if refusal.isScopeProblem { return .insufficientScope }
        switch refusal.statusCode {
        case 401: return .unauthorized
        default: return .contract()
        }
    }
}

/// A queued or running run (``SyncEngine``): its ID in ``SyncRunOwners`` and its task.
private struct RunHandle: Equatable, Sendable {
    let id: UUID
    let task: Task<SyncRunReport, Never>
}

/// A run waiting for the one before it (``SyncEngine``).
private struct QueuedRun {
    var handle: RunHandle
    /// The cursor of a wake-up: skipped when the store is there and nothing waits to be sent.
    var cursorHint: Int64?
    /// The user's own request: sent before the server's `Retry-After`.
    var manual: Bool
    /// Only the rest of a yielded run, which nobody else asked for since.
    var continuation: Bool
}

/// What became of one answer (``SyncEngine``).
private enum AppliedAnswer: Sendable {
    /// Stored, and this many held ops were released with it.
    case stored(ExchangeResult, released: Int)
    /// Not stored: another run stored an answer first ("An overtaken answer").
    case overtaken(ExchangePlan.Overtaken)
    /// Not stored: a further new generation in the same run.
    case repeatedRestore
}

/// Whether the exchanges of one run move it forward (``SyncEngine``, "How a run ends").
private struct RunProgress {
    /// Exchanges in a row that moved nothing forward.
    private(set) var idleExchanges = 0
    /// New generations applied in this run.
    private(set) var restores = 0
    /// Catch-up pages (`backfillSeq`) answered in this run.
    private var catchUpPages: Set<Int64> = []
    /// The ops the exchange before settled: settling them again is no news.
    private var settledBefore: Set<OpID> = []
    /// Answers dropped because of their list of shared projects.
    private var relisted = 0

    /// `true` once two exchanges in a row moved nothing forward.
    var isStalled: Bool { idleExchanges >= 2 }

    /// The answer was overtaken. That says nothing about the server's pages, and takes another run's
    /// write each time. While the store moves on that cannot go on for ever. But two runs could overtake
    /// each other without end if the server named another list each time and nothing else.
    mutating func startOver(_ reason: ExchangePlan.Overtaken) {
        if reason == .relisted {
            relisted += 1
            guard relisted <= 3 else { return }
        }
        idleExchanges = 0
    }

    /// Takes in one applied exchange.
    mutating func record(
        _ plan: ExchangePlan, response: SyncResponse, result: ExchangeResult, settled: Set<OpID>, released: Int
    ) {
        let cursorAdvanced = response.cursor > plan.cursor
        var newCatchUpPage = false
        if let page = response.backfillSeq, page != plan.request.backfillAck {
            newCatchUpPage = catchUpPages.insert(page).inserted
        }
        let newlySettled = !settled.isSubset(of: settledBefore)
        settledBefore = settled
        if result.regenerated { restores += 1 }
        let advanced =
            cursorAdvanced || newCatchUpPage || newlySettled || result.restamped > 0 || released > 0
            || result.regenerated || result.settledOwnership
        idleExchanges = advanced ? 0 : idleExchanges + 1
    }
}

/// What the last check of the server's version found (``SyncEngine``, issue #31).
private enum ServerCheck {
    /// To be read before the next exchange: never read by this engine, or a reconnect,
    /// a restore or Retry since.
    case due(previousRefusal: AppError?)
    /// Supported, newer than tested, or unknown: exchanges go on until it is due again.
    case passed
    /// Below the supported minimum (`contract(serverVersion:minimumVersion:)`): automatic
    /// runs stop with it and do not ask again.
    case refused(AppError)
}

/// The server's `Retry-After` while it lasts (``SyncEngine``).
private struct ServerRetryHint {
    /// When automatic runs may be sent again, on the monotonic clock.
    var deadline: ContinuousClock.Instant
    /// What the next launch reads back.
    var stored: StoredServerRetryHint
}

/// The server's `Retry-After` as kept for the next launch (`sync_meta`): the monotonic
/// clock does not survive a restart of the device, so its end is kept on the wall clock,
/// beside the wait the server asked for, which caps it.
struct StoredServerRetryHint: Codable, Hashable, Sendable {
    /// When the wait ends on the wall clock.
    var notBefore: Date
    /// The wait the server asked for (at most an hour): the longest a launch waits,
    /// whatever the wall clock says.
    var retryAfter: TimeInterval
}
