import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import Synchronization

/// The transport rejected the complete encoded body before submitting any operations.
package enum SyncPreflightError: Error {
    case bodyTooLarge
    case refreshMemberships
    case supersededOversizedText
    /// A change of the request left the outbox after it was planned (``UnsentMoves/submit(_:in:)``).
    case withdrawn
}

/// Sends one exchange (`POST /api/v1/sync`). ``OpenTodoClient`` is the real one.
public protocol SyncTransport: Sendable {
    /// - Throws: `AppError`, `OpenTodoRefusal`, `CancellationError`, or what the client's
    ///   `AuthProvider` throws.
    func exchange(_ request: SyncRequest) async throws -> SyncResponse
}

extension OpenTodoClient: SyncTransport {
    /// ``OpenTodoClient/sync(_:)``: the client repeats only a request without ops.
    public func exchange(_ request: SyncRequest) async throws -> SyncResponse {
        try await sync(request)
    }
}

/// Reads the server's version (`GET /api/v1/health`), which ``SyncEngine`` checks before
/// the first exchange after a reconnect or a changed server (issue #31).
/// ``OpenTodoClient`` is the real one.
public protocol ServerVersionCheck: Sendable {
    /// - Returns: what the reported version means for this client; ``ServerCompatibility/unknown``
    ///   when it reported none it could parse (`dev`).
    /// - Throws: `AppError.contract(serverVersion:minimumVersion:)` for a version below the
    ///   supported minimum (also for a server without the health route, older than 1.1.0),
    ///   any other `AppError`, `OpenTodoRefusal`, `CancellationError`, or what the client's
    ///   `AuthProvider` throws.
    func checkServerVersion() async throws -> ServerCompatibility
}

extension OpenTodoClient: ServerVersionCheck {}

/// Why a sync should run. The app reports these; the engine decides when to run
/// (``SyncEngine/trigger(_:)``).
///
/// Upstream triggers (docs/sync.md v1.15.0, "Exchange"): "250 ms after a local edit …, on
/// `online`, when the tab becomes visible, on a live wake-up, on every (re)connection of
/// the live channel, periodically (every 30 s, relaxed to 5 min while live updates are
/// connected), and manually".
public enum SyncTrigger: Hashable, Sendable {
    /// The app started.
    case launch
    /// The app came to the foreground.
    case foreground
    /// A local change was stored. Debounced (``SyncEngineConfiguration/localChangeDelay``).
    case localChange
    /// The network path became satisfied again (or the computer woke from sleep). Clears
    /// the backoff and runs at once; the server's version is read again before that run's
    /// first exchange (issue #31).
    case networkAvailable
    /// A wake-up: the live channel's `ops` event (`data: {"cursor":158}`) or a push.
    /// With a cursor the run is skipped when the stored cursor is already there and
    /// nothing waits to be sent; `nil` (a membership event carries no cursor) always runs.
    case pushHint(cursor: Int64?)
    /// The app's poll timer.
    case periodic
    /// The user asked (pull to refresh, "Sync now").
    case manual
}

/// Tuning of a ``SyncEngine``. Defaults follow the official web app (docs/sync.md
/// v1.15.0, "Exchange" and "Limits").
public struct SyncEngineConfiguration: Sendable {
    public static let defaultBytesPerRequest = 2_000_000
    /// Ops per request: "about 500 ops per request and never more than 1,000".
    public var opsPerRequest: Int
    /// Estimated bytes per request: "never more than … 2 MB (each value counted in UTF-8
    /// and grown by a third and 100 bytes for encryption, so a request stays under the
    /// 4 MB body limit)".
    public var bytesPerRequest: Int
    /// "250 ms after a local edit".
    public var localChangeDelay: TimeInterval
    /// A stream of edits still syncs at least this often.
    public var localChangeMaximumDelay: TimeInterval
    /// Run on ``SyncTrigger/localChange`` and retry transient failures with ``retry``.
    /// Off: only ``SyncEngine/sync(manual:)`` and the other triggers run (tests, previews).
    public var automaticSync: Bool
    /// Backoff between automatic runs after a transient failure (1 s doubling to 30 s).
    /// `offline` waits for ``SyncTrigger/networkAvailable``, unless the connection was dropped
    /// (``SyncEngine``); a `Retry-After` is honoured.
    public var retry: RetryPolicy
    /// Requests per run. A run that reaches it without stalling reports
    /// ``SyncRunReport/Outcome/yielded`` and the next run goes on from the stored cursor
    /// and outbox; a server that repeats itself stops the run long before
    /// (``SyncRunReport/Outcome/stalled``).
    public var maximumExchangesPerRun: Int
    /// Runs queued in a row after a yielded one, with ``automaticSync`` only. A run that a
    /// trigger or ``SyncEngine/sync(manual:)`` started has the full number again.
    public var maximumContinuations: Int
    /// After changes that were held for a blocked request (a challenge, an HTML or proxy
    /// answer, a sign-in) were sent again and blocked again: how long the next attempt
    /// waits, doubling up to ``heldRetryMaximumDelay``. The first attempt of an engine and
    /// the "Retry" action do not wait.
    public var heldRetryDelay: TimeInterval
    public var heldRetryMaximumDelay: TimeInterval
    /// A random value in `0...1` for backoff jitter.
    public var jitter: @Sendable () -> Double
    /// The device's zone, for `tzOffset` (minutes east of UTC).
    public var timeZone: @Sendable () -> TimeZone

    public init(
        opsPerRequest: Int = 500,
        bytesPerRequest: Int = SyncEngineConfiguration.defaultBytesPerRequest,
        localChangeDelay: TimeInterval = 0.25,
        localChangeMaximumDelay: TimeInterval = 2,
        automaticSync: Bool = true,
        retry: RetryPolicy = RetryPolicy(maximumAttempts: 6),
        maximumExchangesPerRun: Int = 10_000,
        maximumContinuations: Int = 3,
        heldRetryDelay: TimeInterval = 20,
        heldRetryMaximumDelay: TimeInterval = 900,
        jitter: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
        timeZone: @escaping @Sendable () -> TimeZone = { TimeZone.current }
    ) {
        self.opsPerRequest = min(max(1, opsPerRequest), OutboxBatchPlanner.serverMaximumOps)
        self.bytesPerRequest = max(1, bytesPerRequest)
        self.localChangeDelay = max(0, localChangeDelay)
        self.localChangeMaximumDelay = max(localChangeDelay, localChangeMaximumDelay)
        self.automaticSync = automaticSync
        self.retry = retry
        self.maximumExchangesPerRun = max(1, maximumExchangesPerRun)
        self.maximumContinuations = max(0, maximumContinuations)
        self.heldRetryDelay = max(0, heldRetryDelay)
        self.heldRetryMaximumDelay = max(self.heldRetryDelay, heldRetryMaximumDelay)
        self.jitter = jitter
        self.timeZone = timeZone
    }
}

/// Wall-clock time, monotonic time and sleeping, injected so tests control all three.
public struct SyncEngineClock: Sendable {
    /// The wall clock: the times stored with changes and sent to the server.
    public var now: @Sendable () -> Date
    /// The clock for the waits the engine measures itself (the server's `Retry-After`, the
    /// wait before held changes are sent again). It keeps running while the device sleeps
    /// and does not move when the user or a time server sets the device's clock.
    public var monotonicNow: @Sendable () -> ContinuousClock.Instant
    public var sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        now: @escaping @Sendable () -> Date,
        monotonicNow: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void
    ) {
        self.now = now
        self.monotonicNow = monotonicNow
        self.sleep = sleep
    }

    public static let system = SyncEngineClock(
        now: { Date() },
        sleep: { seconds in try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000)) }
    )
}

/// What the engine is doing, for the sync status.
public struct SyncActivity: Hashable, Sendable {
    /// A run is in progress.
    public var isSyncing: Bool
    /// The last run could not reach the server (`offline`, `tunnelUnavailable`, `timeout`).
    public var isOffline: Bool
    /// The failure the last run stopped with; `nil` after a successful run.
    public var lastError: AppError?
    /// The OpenTodo error code when the server refused a whole request (for example
    /// `insufficient_scope` or `token_restricted` for a token that may not sync).
    public var lastRefusal: OpenTodoErrorCode?

    public init(
        isSyncing: Bool = false, isOffline: Bool = false, lastError: AppError? = nil,
        lastRefusal: OpenTodoErrorCode? = nil
    ) {
        self.isSyncing = isSyncing
        self.isOffline = isOffline
        self.lastError = lastError
        self.lastRefusal = lastRefusal
    }
}

/// Something the engine skipped or noticed that is not a failure of the run. Never holds
/// values or content: entity IDs, field names and codes only.
public enum SyncDiagnostic: Hashable, Sendable {
    /// A pulled value of a modelled field did not decode; the row keeps its previous
    /// value of that field, the register keeps the server's value.
    case skippedValue(entity: EntityRef, field: String)
    /// A local op cannot be sent (malformed entity ID, value not JSON or over the size
    /// limit); it was marked failed instead of failing the whole request.
    case unsendableOp(entity: EntityRef, field: String)
    /// The server refused a whole request with this status and code.
    case refusedRequest(statusCode: Int, code: OpenTodoErrorCode)
}

/// The result of one run of the client loop.
public struct SyncRunReport: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        /// The server had nothing more and nothing sendable was left.
        case completed
        /// The run used its requests (``SyncEngineConfiguration/maximumExchangesPerRun``)
        /// without stalling, and work is left: the server has more pages, or changes wait to
        /// be sent. Not complete and not a failure: what was applied is
        /// stored (cursor, catch-up acknowledgement, outbox), so the next run, also after a
        /// restart, goes on from there and sends no op twice. With automatic sync the engine
        /// queues that run at once (``SyncEngineConfiguration/maximumContinuations``).
        case yielded
        /// Two exchanges in a row moved nothing forward: the server answered with the same
        /// cursor and no new catch-up page and settled no sent op (a repeated page, for
        /// example from a cache in front of it), or named a second new generation within the
        /// run. Stopped as a failure of the server's answers: the status shows
        /// ``AppError/contract(serverVersion:minimumVersion:)`` and no timer retries it; ops
        /// it did not settle stay queued with their IDs.
        case stalled
        /// A ``SyncTrigger/pushHint(cursor:)`` for a cursor already reached, or an
        /// automatic run before the server's `Retry-After` has passed (the retry armed for
        /// that time sends the changes), one kept back while the user reviews blocked changes
        /// (``SyncEngine/setAutomaticRunsHeld(_:)``), or a run superseded by a reconnect before
        /// sending.
        case skipped
        /// Stopped with this failure; sendable ops stay queued (transient) or were
        /// marked failed (sign-in, access, challenge, contract). Those a blocked request
        /// failed for are sent again after an exchange succeeded (``SyncEngine``). A run
        /// that the server's version check stopped (issue #31: a server below the supported
        /// version, or a check that could not reach it) sent nothing: every op stays queued
        /// as it was, with its ID, and the cursor stays where it was.
        case stopped(AppError)
        /// The local store failed; nothing of the failed step was applied.
        case localStoreFailure
        /// The credentials could not be produced (the Keychain cannot be read yet): nothing
        /// was sent, the ops stay queued, and nothing asks for a sign-in.
        case credentialsUnavailable
        /// The encrypted session explains why it paused. Keep the pending operations
        /// and cursor until the user can resolve the problem.
        case transferPaused
        case cancelled
    }

    public var outcome: Outcome
    /// Requests that got an answer.
    public var exchanges: Int
    /// Ops handed to the network (counted once per request).
    public var opsSent: Int
    /// Ops the server confirmed (applied or duplicates).
    public var opsAcknowledged: Int
    /// Ops pulled from other devices.
    public var opsPulled: Int
    /// Ops the server refused for good, with the reason.
    public var refused: [OpRejection]
    public var diagnostics: [SyncDiagnostic]

    public init(
        outcome: Outcome = .completed, exchanges: Int = 0, opsSent: Int = 0, opsAcknowledged: Int = 0,
        opsPulled: Int = 0, refused: [OpRejection] = [], diagnostics: [SyncDiagnostic] = []
    ) {
        self.outcome = outcome
        self.exchanges = exchanges
        self.opsSent = opsSent
        self.opsAcknowledged = opsAcknowledged
        self.opsPulled = opsPulled
        self.refused = refused
        self.diagnostics = diagnostics
    }
}

/// A value several observers watch: every subscriber gets the current value at once and
/// every later one.
final class ActivityBroadcast: Sendable {
    private struct State {
        var value: SyncActivity
        var subscribers: [UUID: AsyncStream<SyncActivity>.Continuation] = [:]
    }

    private let state = Mutex(State(value: SyncActivity()))

    var value: SyncActivity { state.withLock { $0.value } }

    func update(_ change: (inout SyncActivity) -> Void) {
        let (value, subscribers, changed) = state.withLock { state in
            let before = state.value
            change(&state.value)
            return (state.value, Array(state.subscribers.values), before != state.value)
        }
        guard changed else { return }
        for subscriber in subscribers { subscriber.yield(value) }
    }

    func stream() -> AsyncStream<SyncActivity> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: SyncActivity.self, bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        let value = state.withLock { state in
            state.subscribers[token] = continuation
            return state.value
        }
        continuation.yield(value)
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.subscribers.removeValue(forKey: token) }
        }
        return stream
    }
}
