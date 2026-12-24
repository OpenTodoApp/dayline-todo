import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
import Synchronization
import Testing
@testable import OpenTodoRepository

/// A clock the test moves by hand. Sleeping returns at once.
final class TestClock: Sendable {
    private let date: Mutex<Date>

    init(_ date: Date = Fixtures.referenceDate) {
        self.date = Mutex(date)
    }

    var now: Date { date.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        date.withLock { $0 = $0.addingTimeInterval(seconds) }
    }

    var clock: LiveRepositoryClock {
        LiveRepositoryClock(now: { self.now }, sleep: { _ in })
    }
}

/// A day-change signal the test fires by hand.
final class ManualDayChanges: Sendable {
    private struct Observers {
        var active: [UUID: AsyncStream<Void>.Continuation] = [:]
        var total = 0
        /// Who waits for a number of active subscribers (``waitForActiveSubscribers(_:)``).
        var watchers: [UUID: AsyncStream<Int>.Continuation] = [:]

        func tellWatchers() {
            for watcher in watchers.values { watcher.yield(active.count) }
        }
    }

    private let observers = Mutex(Observers())

    var signal: DayChangeSignal {
        DayChangeSignal { [self] in
            let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
            let id = UUID()
            observers.withLock {
                $0.active[id] = continuation
                $0.total += 1
                $0.tellWatchers()
            }
            continuation.onTermination = { [weak self] _ in
                self?.observers.withLock {
                    $0.active[id] = nil
                    $0.tellWatchers()
                }
            }
            return stream
        }
    }

    var subscriberCount: Int { observers.withLock { $0.total } }
    var activeSubscriberCount: Int { observers.withLock { $0.active.count } }

    /// `true` once `count` subscribers are active, woken by each one that comes or goes (no
    /// polling, no deadline). `false` only when the calling task is cancelled, for example by a
    /// test's time limit.
    func waitForActiveSubscribers(_ count: Int) async -> Bool {
        let (counts, watcher) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        observers.withLock {
            $0.watchers[id] = watcher
            watcher.yield($0.active.count)
        }
        defer { observers.withLock { $0.watchers[id] = nil } }
        for await active in counts where active == count { return true }
        return false
    }

    func fire() {
        for continuation in observers.withLock({ Array($0.active.values) }) { continuation.yield() }
    }
}

/// Which `LocalStore` a test runs against.
enum StoreKind: String, CaseIterable, CustomTestStringConvertible, Sendable {
    case inMemory
    case sqlite

    func make(
        tasks: [TaskItem] = [], projects: [Project] = [], sections: [ProjectSection] = [], labels: [TaskLabel] = [],
        places: [Place] = [], reminders: [Reminder] = []
    ) async throws -> any LocalStore {
        switch self {
        case .inMemory:
            return InMemoryLocalStore(
                deviceID: "opentodo-apple:test-device", projects: projects, tasks: tasks, sections: sections,
                labels: labels, places: places, reminders: reminders)
        case .sqlite:
            let store = try SQLiteLocalStore.inMemory()
            try await store.write { tx in
                for project in projects { try tx.upsertProject(project) }
                for task in tasks { try tx.upsertTask(task) }
                for section in sections { try tx.upsertSection(section) }
                for label in labels { try tx.upsertLabel(label) }
                for place in places { try tx.upsertPlace(place) }
                for reminder in reminders { try tx.upsertReminder(reminder) }
            }
            return store
        }
    }

    var testDescription: String { rawValue }
}

/// A repository on `store`, talking to `server` through a real `OpenTodoClient` whose
/// retries do not wait.
struct Harness {
    let server: FakeServer
    let store: any LocalStore
    let clock: TestClock
    let client: OpenTodoClient
    let repository: LiveRepository

    init(
        _ kind: StoreKind = .inMemory, tasks: [TaskItem] = [], projects: [Project] = [],
        sections: [ProjectSection] = [], labels: [TaskLabel] = [], places: [Place] = [],
        reminders: [Reminder] = [], server: FakeServer = FakeServer(),
        retry: RetryPolicy = .default, autoSync: Bool = false,
        dayChanges: DayChangeSignal = .never, userID: UserID? = nil
    ) async throws {
        self.server = server
        self.store = try await kind.make(
            tasks: tasks, projects: projects, sections: sections, labels: labels, places: places, reminders: reminders)
        self.clock = TestClock()
        let configuration = ServerConfiguration(baseURL: URL(string: "https://opentodo.example.com")!)!
        self.client = OpenTodoClient(
            server: configuration, transport: server, auth: OpenTodoTokenAuth(token: "ot_test_token_not_real"),
            retryPolicy: retry,
            environment: ClientEnvironment(now: { Fixtures.referenceDate }, jitter: { 0.5 }, sleep: { _ in }))
        self.repository = LiveRepository(
            store: store, client: client, clock: clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: autoSync, jitter: { 0.5 }), dayChanges: dayChanges,
            userID: userID)
    }

    /// Creates a task with a fixed title and returns its ID.
    @discardableResult
    func create(_ title: String, id: TaskID = .generate(), due: Due? = nil) async throws -> (TaskID, CommandID) {
        let task = TaskItem(id: id, title: title, due: due, createdAt: clock.now)
        let commandID = try await repository.perform(.create(id: .generate(), task: task))
        return (id, commandID)
    }

    func task(_ id: TaskID) async throws -> TaskItem? {
        try await store.task(id)
    }

    func outbox() async throws -> [PendingOp] {
        try await store.pendingOps(.all, limit: nil)
    }
}

/// The first value from `stream` that satisfies `predicate`, or `nil` after `timeout`.
func firstValue<Element: Sendable>(
    from stream: AsyncStream<Element>,
    timeout: Duration = .seconds(20),
    where predicate: @escaping @Sendable (Element) -> Bool = { _ in true }
) async -> Element? {
    await withTaskGroup(of: Element?.self) { group in
        group.addTask {
            for await element in stream where predicate(element) { return element }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}

/// The JSON value of an op, decoded.
func jsonValue(_ data: Data) -> JSONValue? {
    try? JSONDecoder().decode(JSONValue.self, from: data)
}
