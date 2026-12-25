import Dispatch
import Foundation
import GRDB
import OpenTodoModel
import Synchronization

/// Where an observed query runs again after a commit, and how it knows which commits matter.
///
/// ``writer`` is the default: it is right for every query, but the commit's caller waits for
/// the query. ``fixed(_:)`` is opted into per query, once every table it can read is known.
enum QueryTracking: Sendable {
    /// On the writer connection, before the commit's write returns. The tables are those the
    /// latest run read. A query with a cache on the writer connection needs this
    /// (``SubtaskRowsCache``, ``CompletedTaskCounter``): on any other connection it reads
    /// everything again after every commit.
    case writer
    /// On a reader connection of a `DatabasePool`, after a commit that changes one of these
    /// tables: the write does not wait. GRDB takes the tables from the first run and never
    /// looks again, so they have to include what a run can skip. A list without rows, or with
    /// an empty outbox, reads no sync states, and a run that meets a value it cannot decode
    /// stops there. A table left out here is a change the user never sees.
    ///
    /// A `DatabaseQueue` (encrypted accounts, tests) has no other connection. There it is as
    /// ``writer``, which follows fewer tables while the outbox is empty.
    case fixed(Set<String>)
}

/// Every table the opted-in queries of `SQLiteQueries` can read. An FTS or label membership
/// row changes only with its task, through triggers, so `tasks` stands for those tables too.
extension QueryTracking {
    /// The outbox ops of a task and of its reminders (`SQLiteQueries.taskStatuses`), read only
    /// when a list has rows and the outbox has ops.
    private static let syncStates: Set<String> = ["pending_ops", "reminders"]

    /// Tasks and the state of their projects, without sync states: the open counts, Spotlight.
    static let taskFacts: QueryTracking = .fixed(["tasks", "projects"])
    /// The same for the count of each label.
    static let labelCounts: QueryTracking = .fixed(["tasks", "projects", "labels"])
    /// The Inbox reads no project.
    static let inbox: QueryTracking = .fixed(syncStates.union(["tasks"]))
    /// Any other list of tasks, and one visible task.
    static let taskList: QueryTracking = .fixed(syncStates.union(["tasks", "projects"]))
    /// The sections are read after the tasks.
    static let groupedProject: QueryTracking = .fixed(syncStates.union(["tasks", "projects", "sections"]))
    static let labelTasks: QueryTracking = .fixed(syncStates.union(["tasks", "projects", "labels"]))
    /// The last sync time is read after the ops.
    static let outbox: QueryTracking = .fixed(["pending_ops", "sync_state"])
}

/// One observed query of ``SQLiteLocalStore``, kept alive until its stream is dropped.
///
/// GRDB ends an observation at its first error. Here the stream stays open instead, keeps
/// its last value and starts the query again: after `retryDelay`, or at once when the user
/// asks (``ReadHealthMonitor/retry()``). What the query could not read goes to `health`.
final class QueryObservation<Value: Sendable & Equatable>: Sendable {
    private struct Result: Sendable, Equatable {
        /// `nil` when a stored value the whole result depends on cannot be decoded. The
        /// query is still observed, so the commit that repairs the value is noticed.
        var value: Value?
        var unreadable: Set<String>
    }

    private struct State {
        var cancellable: AnyDatabaseCancellable?
        var retry: Task<Void, Never>?
        var last: Value?
        /// Names the running observation; events of an earlier one are dropped.
        var attempt = 0
        var failures = 0
        var isEnded = false
    }

    private let writer: any DatabaseWriter
    private let queue: DispatchQueue
    private let health: ReadHealthMonitor
    private let retryDelay: @Sendable (Int) -> Duration
    private let tracking: QueryTracking
    private let fetch: @Sendable (Database, UnreadableTasks) throws -> Value
    private let continuation: AsyncStream<Value>.Continuation
    private let id = UUID()
    private let state = Mutex(State())

    init(
        writer: any DatabaseWriter, queue: DispatchQueue, health: ReadHealthMonitor,
        retryDelay: @escaping @Sendable (Int) -> Duration, tracking: QueryTracking = .writer,
        continuation: AsyncStream<Value>.Continuation,
        fetch: @escaping @Sendable (Database, UnreadableTasks) throws -> Value
    ) {
        self.writer = writer
        self.queue = queue
        self.health = health
        self.retryDelay = retryDelay
        self.tracking = tracking
        self.continuation = continuation
        self.fetch = fetch
    }

    func start() {
        health.add(id, restart: { [weak self] in self?.restart() }, end: { [weak self] in self?.end() })
        restart()
    }

    func end() {
        let (cancellable, retry) = state.withLock { state in
            state.isEnded = true
            defer { (state.cancellable, state.retry) = (nil, nil) }
            return (state.cancellable, state.retry)
        }
        retry?.cancel()
        cancellable?.cancel()
        health.remove(id)
    }

    /// Runs the query again; after a failure only when `failed` is still the latest attempt.
    private func restart(after failed: Int? = nil) {
        let started = state.withLock { state -> (attempt: Int, old: AnyDatabaseCancellable?, retry: Task<Void, Never>?)? in
            guard !state.isEnded, failed == nil || failed == state.attempt else { return nil }
            state.attempt += 1
            defer { (state.cancellable, state.retry) = (nil, nil) }
            return (state.attempt, state.cancellable, failed == nil ? state.retry : nil)
        }
        guard let (attempt, old, retry) = started else { return }
        retry?.cancel()
        old?.cancel()

        let cancellable = observation().removeDuplicates().start(
            in: writer, scheduling: .async(onQueue: queue),
            onError: { [weak self] _ in self?.failed(attempt) },
            onChange: { [weak self] result in self?.received(result, attempt) })
        let isCurrent = state.withLock { state in
            guard !state.isEnded, state.attempt == attempt else { return false }
            state.cancellable = cancellable
            return true
        }
        if !isCurrent { cancellable.cancel() }
    }

    /// The query as GRDB observes it (``QueryTracking``).
    private func observation() -> ValueObservation<ValueReducers.Fetch<Result>> {
        let fetch = fetch
        let read: @Sendable (Database) throws -> Result = { db in
            let unreadable = UnreadableTasks()
            do {
                return Result(value: try fetch(db, unreadable), unreadable: unreadable.ids)
            } catch LocalStoreError.corruptValue {
                return Result(value: nil, unreadable: unreadable.ids)
            }
        }
        guard case let .fixed(tables) = tracking, writer is DatabasePool else { return .tracking(read) }
        return .trackingConstantRegion { db in
            // First: the query may return, or stop at a damaged value, before it reads them all.
            for table in tables {
                if table == "pending_ops" {
                    // Retrying an upload only changes attempts. Neither list badges nor
                    // outbox counts depend on that column, even on the fallback decode path.
                    try db.registerAccess(
                        to: Table(table).select(
                            Column("id"), Column("command_id"), Column("entity"), Column("entity_id"),
                            Column("status"), Column("status_detail")))
                } else {
                    try db.registerAccess(to: Table(table))
                }
            }
            return try read(db)
        }
    }

    private func received(_ result: Result, _ attempt: Int) {
        let (isCurrent, new) = state.withLock { state -> (Bool, Value?) in
            guard !state.isEnded, state.attempt == attempt else { return (false, nil) }
            state.failures = 0
            guard let value = result.value, value != state.last else { return (true, nil) }
            state.last = value
            return (true, value)
        }
        guard isCurrent else { return }
        health.update(
            id, unreadable: result.unreadable, isFailing: result.value == nil && result.unreadable.isEmpty)
        if let new { continuation.yield(new) }
    }

    private func failed(_ attempt: Int) {
        let failures = state.withLock { state -> Int? in
            guard !state.isEnded, state.attempt == attempt else { return nil }
            state.failures += 1
            let delay = retryDelay(state.failures)
            state.retry = Task { [weak self] in
                guard (try? await Task.sleep(for: delay)) != nil else { return }
                self?.restart(after: attempt)
            }
            return state.failures
        }
        // One failure that the first retry clears is not worth a notice.
        if let failures, failures > 1 { health.update(id, isFailing: true) }
    }
}

/// Tells its listeners that a commit changed what they wait for. It reads nothing, so a
/// listener costs a commit no query (issue #61).
final class CommitSignal: Sendable {
    private let listeners = Mutex<[UUID: AsyncStream<Void>.Continuation]>([:])

    /// The signals from now on, until the stream is dropped. Those a listener has not taken
    /// yet count as one.
    func stream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners.withLock { $0[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            _ = self?.listeners.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    func send() {
        // Outside the lock, which a stream that ends meanwhile needs.
        for listener in listeners.withLock({ Array($0.values) }) { listener.yield() }
    }
}

/// What the observed queries of a store cannot read, together (``LocalDataHealth``).
final class ReadHealthMonitor: Sendable {
    private struct Query {
        var unreadable: Set<String> = []
        var isFailing = false
        var restart: @Sendable () -> Void
        var end: @Sendable () -> Void
    }

    private struct State {
        var queries: [UUID: Query] = [:]
        var isClosing = false
        var observers: [UUID: AsyncStream<LocalDataHealth>.Continuation] = [:]
        var latest = LocalDataHealth.healthy
    }

    // Serialize publishers so an older value cannot overtake a newer one. Termination
    // needs only the state lock, which must be free while a stream is being resumed.
    private let publication = Mutex<Void>(())
    private let state = Mutex(State())

    func add(_ id: UUID, restart: @escaping @Sendable () -> Void, end: @escaping @Sendable () -> Void = {}) {
        let closing = state.withLock { state in
            guard !state.isClosing else { return true }
            state.queries[id] = Query(restart: restart, end: end)
            return false
        }
        // A retained view may subscribe while the old account's database is being replaced.
        // End outside the lock because the callback unregisters the query.
        if closing { end() }
    }

    func remove(_ id: UUID) {
        change { $0[id] = nil }
    }

    /// - Parameter unreadable: The tasks left out; `nil` keeps what was known.
    func update(_ id: UUID, unreadable: Set<String>? = nil, isFailing: Bool) {
        change { queries in
            if let unreadable { queries[id]?.unreadable = unreadable }
            queries[id]?.isFailing = isFailing
        }
    }

    /// Runs every failing query again now.
    func retry() {
        let failing = state.withLock { state in state.queries.values.filter(\.isFailing).map(\.restart) }
        for restart in failing { restart() }
    }

    /// Ends every query, for a database that closes: none reads or is retried any more.
    /// Their streams stay open and keep the last value.
    func endQueries() {
        let ends = state.withLock { state in
            state.isClosing = true
            return state.queries.values.map(\.end)
        }
        for end in ends { end() }
    }

    /// The current health right away, then every change of it.
    func stream() -> AsyncStream<LocalDataHealth> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: LocalDataHealth.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        publication.withLock { _ in
            let initial = state.withLock { state in
                state.observers[id] = continuation
                return state.latest
            }
            continuation.yield(initial)
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
        }
        return stream
    }

    private func change(_ edit: (inout [UUID: Query]) -> Void) {
        publication.withLock { _ in
            let delivery = state.withLock { state -> (LocalDataHealth, [AsyncStream<LocalDataHealth>.Continuation])? in
                edit(&state.queries)
                let unreadable = state.queries.values.reduce(into: Set<String>()) { $0.formUnion($1.unreadable) }
                let health = LocalDataHealth(
                    unreadableTaskCount: unreadable.count,
                    isReadFailing: state.queries.values.contains(where: \.isFailing))
                guard health != state.latest else { return nil }
                state.latest = health
                return (health, Array(state.observers.values))
            }
            guard let (health, observers) = delivery else { return }
            for observer in observers { observer.yield(health) }
        }
    }
}
