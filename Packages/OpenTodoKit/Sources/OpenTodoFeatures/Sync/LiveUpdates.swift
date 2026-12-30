import Foundation
import Observation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoSync

/// Opens the signed-in account's live-updates stream.
package struct LiveUpdatesSource: Sendable {
    /// Opens one connection: returns once the server answered with an event stream.
    package var open: @Sendable () async throws -> SyncEventStream

    package init(open: @escaping @Sendable () async throws -> SyncEventStream) {
        self.open = open
    }

    /// `GET /api/v1/sync/events` through the account's API client (so through its pausable
    /// transport and credentials), for the device ID its sync engine uses.
    package static func live(client: OpenTodoClient, engine: SyncEngine) -> LiveUpdatesSource {
        LiveUpdatesSource { try await client.syncEvents(device: try await engine.deviceID()) }
    }
}

/// Keeps the account's live-updates stream open while the app wants it, and turns its
/// events into sync wake-ups (docs/architecture.md, "Live updates"; upstream
/// docs/sync.md v1.15.0, "Live updates", in docs/server-contract.md).
///
/// - **When:** a stream is open while a source is attached (an account's repository is
///   open), the app wants it (``setEnabled(_:)``: the iPhone while the app is in the
///   foreground, the Mac while the app runs) and the account is not waiting for "Sign in
///   again" (``setPaused(_:)``). Detaching (sign-out, another account) closes it.
/// - **Events:** the first event of a connection (a `: ping` or an `ops`) marks it
///   connected: the scheduler's poll relaxes to 5 min and one exchange runs, because
///   wake-ups sent while the stream was down are lost. An `ops` event with a cursor newer
///   than the newest this connection reported sends ``SyncScheduler/liveWakeUp(cursor:)``
///   (the engine also skips a cursor it already has); an older or repeated cursor sends
///   nothing. Each connection starts anew, because a server restored from a backup goes on
///   from a lower cursor. Pings only keep the connection.
/// - **Failures:** a connection that ends, fails, is cancelled by the system or never
///   delivers an event is tried again after 1 s, doubling to 30 s (``retryDelay(afterFailures:)``). A connection that
///   stayed up for ``stableConnection`` after its first event resets that; one that
///   connects and is cut again sooner does not, so a stream that a proxy or a restarting server keeps cutting
///   is not opened, with an exchange each time, every second for as long as the app runs
///   (issue #414). 503 `busy` and 429 wait the server's `Retry-After` when it
///   sends one (at most 5 min). Failures that retrying soon cannot fix (the credentials
///   need a sign-in, the server refuses or lacks the stream, an answer this client cannot
///   read) wait 5 min. While no stream delivers, the scheduler polls every 30 s, so a
///   stream that Cloudflare or a proxy holds back only costs the reconnects.
///
/// Timing comes from an injected clock, so tests run without real sleeps.
@Observable
@MainActor
public final class LiveUpdates {
    public enum State: Hashable, Sendable {
        /// No stream is wanted: no account, the iPhone app in the background, or paused.
        case off
        /// Opening a connection, or waiting for its first event.
        case connecting
        /// The connection delivers events.
        case connected
        /// Waiting this long before the next connection.
        case waiting(Duration)
    }

    /// The delay after the first failure in a row.
    public static let firstRetryDelay: Duration = .seconds(1)
    /// The longest delay between two connections while failures can go away by themselves.
    public static let maximumRetryDelay: Duration = .seconds(30)
    /// The delay after a failure that retrying soon cannot fix, and the cap on the
    /// server's `Retry-After`.
    public static let longRetryDelay: Duration = .seconds(5 * 60)

    /// How long a connection has to stay up after its first event before its end counts
    /// as a first failure again: two of the server's 25 s pings and some delay. A shorter one keeps
    /// the backoff it was opened with.
    public static let stableConnection: Duration = .seconds(60)

    /// The delay after `failures` failures in a row (at least one): 1, 2, 4, 8, 16, then
    /// 30 s (server-contract.md, "Rate limits": "backoff 1 s doubling to 30 s").
    public static func retryDelay(afterFailures failures: Int) -> Duration {
        let doubled = firstRetryDelay * (1 << min(max(failures, 1) - 1, 16))
        return min(doubled, maximumRetryDelay)
    }

    public private(set) var state: State = .off

    /// `true` while the stream delivers events (Settings › Sync, "Live updates").
    public var isConnected: Bool { state == .connected }

    @ObservationIgnored private let scheduler: SyncScheduler
    @ObservationIgnored private let clock: SyncSchedulerClock
    @ObservationIgnored private var source: LiveUpdatesSource?
    @ObservationIgnored private var isEnabled = false
    @ObservationIgnored private var isPaused = false
    @ObservationIgnored private var isNetworkSatisfied: Bool?
    @ObservationIgnored private var run: Task<Void, Never>?
    /// Changes with every restart, so a stale connection never touches the state.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var failures = 0
    /// When the open connection delivered its first event; `nil` while none has.
    @ObservationIgnored private var connectedAt: Date?
    /// The newest cursor the open connection reported.
    @ObservationIgnored private var lastCursor: Int64?

    /// - Parameters:
    ///   - scheduler: where wake-ups go and whose poll relaxes while connected.
    ///   - clock: the delays between connections (tests control it).
    public init(scheduler: SyncScheduler, clock: SyncSchedulerClock = .system) {
        self.scheduler = scheduler
        self.clock = clock
    }

    /// `true` while an account's source is attached.
    public var isAttached: Bool { source != nil }

    // MARK: - Inputs

    /// The account's repository is open: its stream opens when enabled and not paused.
    /// Replaces an attached source (and closes its stream).
    package func attach(_ source: LiveUpdatesSource) {
        self.source = source
        lastCursor = nil
        restart()
    }

    /// The account's repository closed (sign-out, another account): the stream closes.
    public func detach() {
        source = nil
        lastCursor = nil
        restart()
    }

    /// Whether the app wants the stream: on iPhone while the app is in the foreground, on
    /// the Mac while it runs. Repeats of the same value do nothing.
    public func setEnabled(_ isEnabled: Bool) {
        guard isEnabled != self.isEnabled else { return }
        self.isEnabled = isEnabled
        restart()
    }

    /// Paused while the account waits for "Sign in again": its transport lets no request
    /// leave, so the stream closes and opens again once resumed.
    public func setPaused(_ isPaused: Bool) {
        guard isPaused != self.isPaused else { return }
        self.isPaused = isPaused
        restart()
    }

    /// The network path's status: when it becomes satisfied again while waiting for the
    /// next connection, connects at once with a fresh backoff.
    public func networkPathChanged(isSatisfied: Bool) {
        defer { isNetworkSatisfied = isSatisfied }
        guard isSatisfied, isNetworkSatisfied == false, case .waiting = state else { return }
        restart()
    }

    /// The computer woke from sleep (issue #377): the connection it slept with is almost
    /// certainly dead, and noticing that takes up to the idle timeout. So a wanted stream
    /// is opened again at once, with a fresh backoff; its first event runs an exchange.
    /// Nothing while no stream is wanted (no account, disabled, paused).
    public func systemDidWake() {
        guard source != nil, isEnabled, !isPaused else { return }
        restart()
    }

    // MARK: - Connection

    private func restart() {
        run?.cancel()
        run = nil
        generation += 1
        failures = 0
        connectedAt = nil
        scheduler.setLiveChannelConnected(false)
        guard let source, isEnabled, !isPaused else {
            state = .off
            return
        }
        let id = generation
        let clock = clock
        state = .connecting
        run = Task { [weak self] in
            while true {
                guard let delay = await self?.connect(source, id: id) else { return }
                do {
                    try await clock.sleep(delay)
                } catch {
                    return
                }
            }
        }
    }

    /// One connection, until it ends. Returns the delay before the next one, or `nil` when
    /// this run was cancelled or replaced.
    private func connect(_ source: LiveUpdatesSource, id: Int) async -> Duration? {
        guard id == generation, !Task.isCancelled else { return nil }
        state = .connecting
        var serverDelay: Duration?
        do {
            let events = try await source.open()
            for try await event in events {
                guard id == generation else { return nil }
                receive(event)
            }
        } catch is CancellationError {
            // This run's own end is seen below. Otherwise the system cancelled the request
            // (`URLError.cancelled`), and the stream is still wanted: a failure like any other.
        } catch let busy as SyncEventsBusy {
            serverDelay = busy.retryAfter.map(Self.serverDelay)
        } catch let error as AppError {
            if case let .rateLimited(retryAfter) = error {
                serverDelay = retryAfter.map(Self.serverDelay)
            } else if !error.isTransient {
                serverDelay = Self.longRetryDelay
            }
        } catch {
            // OpenTodo refused the stream (a server without it, a token that may not use
            // it) or the credentials could not be read: not something a quick retry fixes.
            serverDelay = Self.longRetryDelay
        }
        guard id == generation, !Task.isCancelled else { return nil }
        scheduler.setLiveChannelConnected(false)
        // Only a connection that held counts as a fresh start; one that was cut right
        // after it connected goes on with the backoff it was opened with.
        if let connectedAt, Self.isStable(from: connectedAt, to: clock.now()) { failures = 0 }
        connectedAt = nil
        failures += 1
        let delay = max(serverDelay ?? .zero, Self.retryDelay(afterFailures: failures))
        state = .waiting(delay)
        return delay
    }

    private func receive(_ event: SyncEvent) {
        if state != .connected {
            state = .connected
            connectedAt = clock.now()
            scheduler.setLiveChannelConnected(true)
            // Upstream runs an exchange on every (re)connection of the live channel: what
            // happened while it was down sent no wake-up.
            scheduler.liveWakeUp(cursor: nil)
            // Nothing of an earlier connection counts: a server restored from a backup goes on
            // from a lower cursor. The engine skips a cursor it has.
            lastCursor = if case let .ops(cursor) = event { cursor } else { nil }
            return
        }
        guard case let .ops(cursor) = event else { return }
        if let cursor {
            if let lastCursor, cursor <= lastCursor { return }
            lastCursor = cursor
        }
        scheduler.liveWakeUp(cursor: cursor)
    }

    /// Whether a connection that delivered from `start` to `end` held for
    /// ``stableConnection``. A clock that was set back counts as not held.
    static func isStable(from start: Date, to end: Date) -> Bool {
        end.timeIntervalSince(start) >= TimeInterval(stableConnection.components.seconds)
    }

    /// A server's `Retry-After`, at most ``longRetryDelay``.
    private static func serverDelay(_ seconds: TimeInterval) -> Duration {
        // Capped first: a longer one may not fit into an `Int64`.
        let capped = min(max(0, seconds), TimeInterval(longRetryDelay.components.seconds))
        return .milliseconds(Int64(capped * 1_000))
    }
}
