import Foundation
import OpenTodoModel
import Synchronization
@testable import OpenTodoWatchBridge

// Issue #81: an encrypted account's tasks on the Watch. Invented tasks only.

/// The clock answers expire by, which tests can move. The time of day is a ``TestClock``.
final class TestInstants: Sendable {
    private let value = Mutex(ContinuousClock().now)

    var now: ContinuousClock.Instant { value.withLock { $0 } }

    func advance(by seconds: TimeInterval) {
        value.withLock { $0 = $0.advanced(by: .seconds(seconds)) }
    }

    var closure: @Sendable () -> ContinuousClock.Instant { { self.now } }
}

/// What the iPhone app sends for an encrypted account: no task, and that the Watch may ask.
func protectedSnapshot(_ key: String = fixtureAccountKey, at date: Date = Times.now) -> TodaySnapshot {
    var snapshot = TodaySnapshot.withheld(at: date, accountKey: key)
    snapshot.setProtected(true)
    return snapshot
}

/// An encrypted account on the iPhone: its state and its tasks, and what was done to them.
final class FakeEncryptedAccount: Sendable {
    private struct State {
        var status = ProtectedWatchAccess.Status.unlocked
        var tasks: [TaskID: TaskItem] = [:]
        var shared: Set<TaskID> = []
        var performed: [Command] = []
        var failure: (any Error & Sendable)?
        /// Runs once, at the first look at a task or at Today.
        var onRead: (@Sendable (FakeEncryptedAccount) -> Void)?
        var checks = 0
    }

    private let state = Mutex(State())

    init(tasks: [TaskItem] = Tasks.all) {
        state.withLock { $0.tasks = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) }) }
    }

    var status: ProtectedWatchAccess.Status {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }

    var performed: [Command] { state.withLock { $0.performed } }
    /// How often a question waited for the first check.
    var checks: Int { state.withLock { $0.checks } }

    func share(_ id: TaskID) {
        state.withLock { _ = $0.shared.insert(id) }
    }

    func fail(with error: (any Error & Sendable)?) {
        state.withLock { $0.failure = error }
    }

    func onRead(_ action: @escaping @Sendable (FakeEncryptedAccount) -> Void) {
        state.withLock { $0.onRead = action }
    }

    private func noteRead() {
        let action = state.withLock { state in
            defer { state.onRead = nil }
            return state.onRead
        }
        action?(self)
    }

    private func task(_ id: TaskID) -> TaskItem? {
        noteRead()
        return state.withLock { $0.tasks[id] }
    }

    private func perform(_ command: Command) throws -> CommandID {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            state.performed.append(command)
            switch command {
            case let .create(_, task): state.tasks[task.id] = task
            case let .complete(_, taskID, completedAt, _): state.tasks[taskID]?.completedAt = completedAt
            case let .uncomplete(_, taskID, _): state.tasks[taskID]?.completedAt = nil
            default: break
            }
            return command.id
        }
    }

    private var openTasks: [TaskItem] {
        state.withLock { $0.tasks.values.filter { !$0.isCompleted } }.sorted { $0.id < $1.id }
    }

    private var today: TodayAhead {
        TodayAhead(TodayBucketing.buckets(for: openTasks, now: Times.now, calendar: Times.calendar))
    }

    var port: ProtectedWatchAccess.Port {
        ProtectedWatchAccess.Port(
            status: { self.status },
            waitUntilChecked: { self.state.withLock { $0.checks += 1 } },
            today: {
                self.noteRead()
                return Self.stream(self.today)
            },
            completedToday: { Self.stream(self.state.withLock { $0.tasks.values.filter(\.isCompleted) }) },
            lists: { Self.stream(WatchListSource(inbox: self.openTasks.filter { $0.due == nil }, upcoming: [])) },
            task: { self.task($0) },
            allowsChange: { task in !self.state.withLock { $0.shared.contains(task.id) } },
            perform: { try self.perform($0) })
    }

    /// The first value; the stream goes on, as a repository's does.
    private static func stream<Value: Sendable>(_ value: Value) -> AsyncStream<Value> {
        AsyncStream { $0.yield(value) }
    }
}
