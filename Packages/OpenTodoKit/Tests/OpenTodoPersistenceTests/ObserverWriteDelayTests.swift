import Dispatch
import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// How long a write waits for the lists that observe it (issue #61), for 1, 5 and 15 of
/// them, with each kind of ``QueryTracking``. `DAYLINE_OBSERVER_DELAY=1` runs it and prints:
///
/// - write: the title edit of one task, as its caller waits for it;
/// - shown: from the start of that edit until every list has the new title;
/// - burst: ten edits one after the other, as a sync writes them, and when all are shown.
///
/// Every subscriber reads Today's rows of its own accord; the app shares equal queries
/// (`ObservationFeed`), so this stands for as many different lists. The times are this
/// host's and no limit is checked. Every task is synthetic.
@Suite(
    "Write delay under observed lists", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_OBSERVER_DELAY"] == "1"))
struct ObserverWriteDelayTests {
    private static let taskCount = 5_000
    private static let rounds = 20
    private static let burst = 10

    @Test(.timeLimit(.minutes(5)), arguments: [1, 5, 15])
    func writeDelay(subscribers: Int) async throws {
        try await measure("on the writer", .writer, subscribers: subscribers)
        try await measure("on a reader", .taskList, subscribers: subscribers)
    }

    private func measure(_ name: String, _ tracking: QueryTracking, subscribers: Int) async throws {
        let url = try TemporaryDatabase.makeURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let pool = try DatabasePool(path: url.path)
        let store = try SQLiteLocalStore(writer: pool, faultInjector: nil)
        try await seed(store, Fixtures.largeTaskList(count: Self.taskCount))
        let (now, calendar) = (Fixtures.referenceDate, Fixtures.referenceCalendar)
        let today = try await store.todaySnapshot(now: now, calendar: calendar)
        let edited = try #require(today.all.first)

        let queue = DispatchQueue(label: "ObserverWriteDelayTests")
        let health = ReadHealthMonitor()
        let lists = (0..<subscribers).map { _ in
            let (stream, continuation) = AsyncStream.makeStream(
                of: TodayBuckets.self, bufferingPolicy: .bufferingNewest(1))
            let observation = QueryObservation(
                writer: pool, queue: queue, health: health, retryDelay: { _ in .seconds(1) }, tracking: tracking,
                continuation: continuation,
                fetch: { db, unreadable in
                    try SQLiteQueries.today(
                        db, now: now, calendar: calendar, includeDetails: false, unreadable: unreadable)
                })
            continuation.onTermination = { _ in observation.end() }
            observation.start()
            return ShownTitle(of: edited.id, in: stream)
        }
        for list in lists { try #require(await list.shows(edited.title)) }
        // Every observation follows the commits from here on, and every reader is free.
        try await pool.barrierWriteWithoutTransaction { _ in }

        var writes: [Duration] = []
        var shown: [Duration] = []
        for round in 1...Self.rounds {
            let title = "Synthetic title \(round)"
            let start = ContinuousClock.now
            try await store.write { try $0.upsertTask(Self.renamed(edited, title)) }
            writes.append(start.duration(to: .now))
            for list in lists { try #require(await list.shows(title)) }
            shown.append(start.duration(to: .now))
        }

        let start = ContinuousClock.now
        for index in 1...Self.burst {
            try await store.write { try $0.upsertTask(Self.renamed(edited, "Synthetic burst \(index)")) }
        }
        let burst = start.duration(to: .now)
        for list in lists { try #require(await list.shows("Synthetic burst \(Self.burst)")) }
        let burstShown = start.duration(to: .now)

        print(
            """
            PERF \(subscribers) lists of \(today.all.count) rows read \(name): \
            write \(Self.summary(writes)), shown \(Self.summary(shown)), \
            burst of \(Self.burst) \(Self.milliseconds(burst)), shown \(Self.milliseconds(burstShown))
            """)
    }

    private static func renamed(_ task: TaskItem, _ title: String) -> TaskItem {
        var task = task
        task.title = title
        return task
    }

    /// The median and the longest.
    private static func summary(_ durations: [Duration]) -> String {
        let sorted = durations.sorted()
        return "p50 \(milliseconds(sorted[sorted.count / 2])) max \(milliseconds(sorted[sorted.count - 1]))"
    }

    private static func milliseconds(_ duration: Duration) -> String {
        String(format: "%.2f ms", duration / .milliseconds(1))
    }
}

/// The latest title a list shows for one task. It keeps no rows, unlike ``Received``.
private final class ShownTitle: Sendable {
    private let title = Mutex<String?>(nil)
    private let reader = Mutex<Task<Void, Never>?>(nil)

    init(of id: TaskID, in stream: AsyncStream<TodayBuckets>) {
        let task = Task { [weak self] in
            for await buckets in stream {
                let latest = buckets.all.first { $0.id == id }?.title
                self?.title.withLock { $0 = latest }
            }
        }
        reader.withLock { $0 = task }
    }

    deinit { reader.withLock { $0?.cancel() } }

    /// `true` once the list shows `expected`; `false` after 30 seconds.
    func shows(_ expected: String) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(30)
        while title.withLock({ $0 }) != expected {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .microseconds(200))
        }
        return true
    }
}
