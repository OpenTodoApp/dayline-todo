import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
@testable import OpenTodoPersistence
@testable import OpenTodoRepository
import Synchronization
import Testing

/// Issue #61: every window, the sync session, the Watch link and each combined list observe
/// the status of the same account. They share the query of the outbox counts.
@Suite("LiveRepository: observers of the status share the outbox counts", .timeLimit(.minutes(1)))
struct LiveStatusObservationTests {
    /// The app's ordinary accounts use a pool, whose reads follow a commit on another
    /// connection; encrypted accounts use a queue, which reads within the commit.
    @Test("A commit runs the query once for five observers; one that joins them runs none", arguments: [false, true])
    func oneQueryPerCommit(pooled: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("opentodo-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let account = try await Account(pool: pooled ? folder.appendingPathComponent("store.sqlite") : nil)
        let observers = (0..<5).map { _ in Statuses(account.repository.status()) }
        for observer in observers { #expect(await observer.latest { $0 == RepositoryStatus() }) }

        for count in 1...3 {
            try await account.settle()
            account.queries.reset()
            try await account.queueChange(count)
            for observer in observers { #expect(await observer.latest { $0.pendingChangeCount == count }) }
            try await account.settle()
            #expect(account.queries.count == 1)
        }

        account.queries.reset()
        let late = Statuses(account.repository.status())
        #expect(await late.latest { $0.pendingChangeCount == 3 })
        #expect(account.queries.count == 0)
        // It follows the later changes like the others.
        try await account.queueChange(4)
        #expect(await late.latest { $0.pendingChangeCount == 4 })
    }

    @Test("A change that leaves the counts equal sends no status, and the next one arrives")
    func equalCounts() async throws {
        let account = try await Account()
        let observers = [Statuses(account.repository.status()), Statuses(account.repository.status())]
        for observer in observers { #expect(await observer.latest { $0 == RepositoryStatus() }) }
        try await account.queueChange(1)
        for observer in observers { #expect(await observer.latest { $0.pendingChangeCount == 1 }) }

        account.queries.reset()
        try await account.queueChange(2, replacing: 1)
        #expect(account.queries.count == 1, "The commit touched the outbox")
        try await account.queueChange(3)
        for observer in observers {
            #expect(await observer.latest { $0.pendingChangeCount == 2 })
            #expect(observer.pendingCounts == [0, 1, 2])
        }
    }

    @Test("An observer that leaves keeps the query of the others; the last one ends it")
    func cancellation() async throws {
        let account = try await Account()
        let first = Statuses(account.repository.status())
        let second = Statuses(account.repository.status())
        #expect(await first.latest { $0 == RepositoryStatus() })
        #expect(await second.latest { $0 == RepositoryStatus() })
        #expect(account.queries.count == 1, "One first read for both")

        await first.cancel()
        account.queries.reset()
        try await account.queueChange(1)
        #expect(account.queries.count == 1)
        #expect(await second.latest { $0.pendingChangeCount == 1 })
        #expect(first.pendingCounts == [0])

        await second.cancel()
        let count = try #require(try await account.changesUntilUnobserved(from: 2), "The query outlived its observers")
        // The next observer reads the store again; it never sees what the others were last sent.
        account.queries.reset()
        let third = Statuses(account.repository.status())
        #expect(await third.latest { $0.pendingChangeCount == count })
        #expect(third.pendingCounts == [count])
        #expect(account.queries.count == 1)
    }

    @Test("Observers that leave before their first status leave no query behind")
    func leavingAtOnce() async throws {
        let account = try await Account()
        for _ in 0..<50 {
            await Statuses(account.repository.status()).cancel()
            // Dropped without being read.
            _ = account.repository.status()
        }
        #expect(try await account.changesUntilUnobserved(from: 1) != nil)
    }

    @Test("Observers that come and go do not disturb one that stays")
    func passingObservers() async throws {
        let account = try await Account()
        let staying = Statuses(account.repository.status())
        #expect(await staying.latest { $0 == RepositoryStatus() })
        account.queries.reset()
        for _ in 0..<50 { await Statuses(account.repository.status()).cancel() }
        #expect(account.queries.count == 0)
        try await account.queueChange(1)
        #expect(account.queries.count == 1)
        #expect(await staying.latest { $0.pendingChangeCount == 1 })
    }

    @Test("Cancelled status readers release a closed SQLite store", arguments: [false, true])
    func closedStoreReleased(pooled: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("opentodo-closed-status-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        weak var store: SQLiteLocalStore?
        let observers: [Statuses]
        do {
            let account = try await Account(pool: pooled ? folder.appendingPathComponent("store.sqlite") : nil)
            store = account.store
            observers = (0..<5).map { _ in Statuses(account.repository.status()) }
            try await account.queueChange(1)
            for observer in observers { try #require(await observer.latest { $0.pendingChangeCount == 1 }) }
            try await account.repository.closeForUpgrade()
        }
        for observer in observers { await observer.cancel() }
        let deadline = ContinuousClock.now + .seconds(10)
        while store != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(store == nil)
        // Keep the windows' cancelled reader handles alive through the release check.
        #expect(observers.allSatisfy { $0.pendingCounts.last == 1 })
    }

    @Test("Observers neither keep the repository alive nor stop with it")
    func repositoryReleased() async throws {
        let account = try await Account()
        let observers: [Statuses]
        weak var released: LiveRepository?
        do {
            let repository = account.harness.repository(store: account.store)
            released = repository
            observers = [Statuses(repository.status()), Statuses(repository.status())]
        }
        for observer in observers { #expect(await observer.latest { $0 == RepositoryStatus() }) }
        let deadline = ContinuousClock.now + .seconds(5)
        while released != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(2)) }
        #expect(released == nil)

        account.queries.reset()
        try await account.queueChange(1)
        for observer in observers { #expect(await observer.latest { $0.pendingChangeCount == 1 }) }
        #expect(account.queries.count == 1)
    }

    /// The in-memory store signals every commit, equal counts included, and without automatic
    /// sync no activity follows a local change. So only the outbox can tell the switch.
    @Test("What only waits for a change of the outbox still hears one that leaves the counts equal")
    func triggersHearEqualCounts() async throws {
        let h = try await Harness(.inMemory)
        let status = Statuses(h.repository.status())
        #expect(await status.latest { $0 == RepositoryStatus() })
        let showsOthers = h.repository.showsOthersTasks()
        #expect(await firstValue(from: showsOthers) == false)
        try await h.repository.setShowsOthersTasks(true)
        #expect(await firstValue(from: showsOthers) { $0 } == true)
        #expect(await status.latest { $0.pendingChangeCount == 1 })

        let counts = try await h.store.outboxSummary()
        try await h.repository.setShowsOthersTasks(false)
        #expect(try await h.store.outboxSummary() == counts, "The unsent change was replaced")
        #expect(await firstValue(from: showsOthers) { !$0 } == false)
        #expect(status.pendingCounts == [0, 1])
    }

    @Test("A source that ends at once ends its subscriber after the value, and the next starts a new source")
    func sourceEndsAtOnce() async {
        let feed = SharedObservation<Int, Int>()
        let starts = Mutex(0)
        for round in 1...3 {
            let stream = feed.stream(0) {
                starts.withLock { $0 += 1 }
                return AsyncStream { continuation in
                    continuation.yield(round)
                    continuation.finish()
                }
            }
            var values: [Int] = []
            for await value in stream { values.append(value) }
            #expect(values == [round])
            #expect(starts.withLock { $0 } == round)
        }
    }
}

/// A repository on SQLite, with a count of the outbox summary's queries.
private struct Account {
    let harness: Harness
    let store: SQLiteLocalStore
    let repository: LiveRepository
    let queries: SummaryQueries
    private let writer: any DatabaseWriter

    /// - Parameter pool: the file of a `DatabasePool`; `nil` for a `DatabaseQueue` in memory.
    ///   With a queue the observations read before the commit's write returns, so their
    ///   queries are counted exactly without waiting.
    init(pool file: URL? = nil) async throws {
        let queries = SummaryQueries()
        self.queries = queries
        var configuration = SQLiteLocalStore.configuration()
        configuration.prepareDatabase { db in
            db.trace { event in
                guard case let .statement(statement) = event,
                    statement.sql.contains("commands.total - others.refusedOnly")
                else { return }
                queries.record()
            }
        }
        if let file {
            writer = try DatabasePool(path: file.path, configuration: configuration)
        } else {
            writer = try DatabaseQueue(configuration: configuration)
        }
        store = try SQLiteLocalStore(writer: writer, faultInjector: nil)
        harness = try await Harness()
        repository = harness.repository(store: store)
    }

    /// Queues one command with one op, in one commit; `replacing` takes back an earlier one in it.
    func queueChange(_ number: Int, replacing earlier: Int? = nil) async throws {
        let op = LocalOp(
            entity: .task(TaskID("task-\(number)")), field: "title", value: Data(#""Synthetic""#.utf8))
        try await store.applyLocalChange(
            LocalChange(
                commandID: CommandID("command-\(number)"), ops: [op],
                cancelling: earlier.map { CommandID("command-\($0)") }, now: Fixtures.referenceDate))
    }

    /// Waits for the reads under way, and until every observation that sent its first value
    /// follows the commits.
    func settle() async throws {
        try await writer.barrierWriteWithoutTransaction { _ in }
    }

    /// Queues changes until five commits in a row run no query: observers start and end it
    /// from other tasks, some of which may still be waiting to run. Only on a queue.
    /// Allow at least five probes even if the runner stalls. The time limit bounds
    /// waiting for the query to stop. Once it stops, finish checking all five commits.
    /// - Returns: the last change number, or `nil` if commits still run the query.
    func changesUntilUnobserved(from first: Int) async throws -> Int? {
        let deadline = ContinuousClock.now + .seconds(5)
        var number = first
        var quiet = 0
        while number < first + 5 || quiet > 0 || ContinuousClock.now < deadline {
            queries.reset()
            try await queueChange(number)
            quiet = queries.count == 0 ? quiet + 1 : 0
            if quiet == 5 { return number }
            number += 1
            try await Task.sleep(for: .milliseconds(2))
        }
        return nil
    }
}

private final class SummaryQueries: Sendable {
    private let runs = Mutex(0)

    var count: Int { runs.withLock { $0 } }
    func record() { runs.withLock { $0 += 1 } }
    func reset() { runs.withLock { $0 = 0 } }
}

/// Collects one observer's statuses until it is cancelled or dropped.
private final class Statuses: Sendable {
    private let received = Mutex<[RepositoryStatus]>([])
    private let reader = Mutex<Task<Void, Never>?>(nil)

    init(_ stream: AsyncStream<RepositoryStatus>) {
        let task = Task { [weak self] in
            for await status in stream { self?.received.withLock { $0.append(status) } }
        }
        reader.withLock { $0 = task }
    }

    deinit { reader.withLock { $0?.cancel() } }

    var pendingCounts: [Int] { received.withLock { $0.map(\.pendingChangeCount) } }

    /// Returns once the observer's loop has ended.
    func cancel() async {
        let task = reader.withLock { $0 }
        task?.cancel()
        await task?.value
    }

    /// `true` once the latest status satisfies `predicate`; `false` after ten seconds.
    func latest(_ predicate: (RepositoryStatus) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if let last = received.withLock({ $0.last }), predicate(last) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return false
    }
}
