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
        /// The row each of ``performed`` was made on.
        var rows: [ShownTask] = []
        /// The marks of the tasks that have the ID of an earlier one.
        var marks: [TaskID: String] = [:]
        var failure: (any Error & Sendable)?
        /// Runs once, at the first look at a task or at Today.
        var onRead: (@Sendable (FakeEncryptedAccount) -> Void)?
        /// Runs once, right after a change was stored.
        var onStored: (@Sendable (FakeEncryptedAccount) -> Void)?
        var checks = 0
        /// The projects chosen for the Watch.
        var projects: [WatchListSource.Project] = []
        /// Answers the lists as they were, as a list that follows the account a moment late.
        var lateLists: WatchListSource?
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
    /// The rows those changes were made on.
    var rows: [ShownTask] { state.withLock { $0.rows } }
    /// How often a question waited for the first check.
    var checks: Int { state.withLock { $0.checks } }

    func share(_ id: TaskID) {
        state.withLock { _ = $0.shared.insert(id) }
    }

    /// From now on the task has the ID of an earlier one; `nil` ends that.
    func mark(_ id: TaskID, as mark: String?) {
        state.withLock { $0.marks[id] = mark }
    }

    func fail(with error: (any Error & Sendable)?) {
        state.withLock { $0.failure = error }
    }

    func onRead(_ action: @escaping @Sendable (FakeEncryptedAccount) -> Void) {
        state.withLock { $0.onRead = action }
    }

    func onStored(_ action: @escaping @Sendable (FakeEncryptedAccount) -> Void) {
        state.withLock { $0.onStored = action }
    }

    /// Chooses projects for the Watch; their tasks are the account's own.
    func choose(_ projects: (id: ProjectID, name: String)...) {
        state.withLock { state in
            state.projects = projects.map { WatchListSource.Project(id: $0.id, name: $0.name, tasks: []) }
        }
    }

    /// From now on the lists stay as they are at this moment; `false` ends that.
    func holdLists(_ isHeld: Bool) {
        let lists = isHeld ? self.lists : nil
        state.withLock { $0.lateLists = lists }
    }

    /// Changes a task on the iPhone.
    func change(_ id: TaskID, _ apply: @Sendable (inout TaskItem) -> Void) {
        state.withLock { state in
            guard var task = state.tasks[id] else { return }
            apply(&task)
            state.tasks[id] = task
        }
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

    private func perform(_ command: Command, for shown: ShownTask) throws -> CommandID {
        let id = try store(command, for: shown)
        let action = state.withLock { state in
            defer { state.onStored = nil }
            return state.onStored
        }
        action?(self)
        return id
    }

    /// As the repository: a change made on a row of another task with the same ID is refused.
    private func store(_ command: Command, for shown: ShownTask) throws -> CommandID {
        try state.withLock { state in
            if let failure = state.failure { throw failure }
            guard shown.namesake == state.marks[shown.id] else { throw CommandError.taskNotFound(shown.id) }
            state.performed.append(command)
            state.rows.append(shown)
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
        state.withLock { $0.tasks.values.filter { !$0.isCompleted && !$0.isDeleted } }.sorted { $0.id < $1.id }
    }

    /// The Inbox, the days after today and the chosen projects.
    private var lists: WatchListSource {
        let open = openTasks
        let days = Set(open.compactMap { $0.due?.date }.filter { $0 > Times.today }).sorted()
        return WatchListSource(
            inbox: open.filter { $0.due == nil && $0.projectID == nil },
            upcoming: days.map { day in UpcomingDay(day: day, tasks: open.filter { $0.due?.date == day }) },
            projects: state.withLock { $0.projects }.map { project in
                WatchListSource.Project(
                    id: project.id, name: project.name, tasks: open.filter { $0.projectID == project.id })
            })
    }

    private var today: TodayAhead {
        let namesakes = state.withLock { state in
            state.marks.reduce(into: [TaskID: TaskNamesake]()) { namesakes, mark in
                namesakes[mark.key] = state.tasks[mark.key].map { TaskNamesake(mark: mark.value, task: $0) }
            }
        }
        return TodayAhead(
            tasks: TodayBucketing.buckets(for: openTasks, now: Times.now, calendar: Times.calendar).all,
            namesakes: namesakes)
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
            lists: { Self.stream(self.state.withLock { $0.lateLists } ?? self.lists) },
            task: { self.task($0) },
            allowsChange: { task in !self.state.withLock { $0.shared.contains(task.id) } },
            perform: { try self.perform($0, for: $1) })
    }

    /// The first value; the stream goes on, as a repository's does.
    private static func stream<Value: Sendable>(_ value: Value) -> AsyncStream<Value> {
        AsyncStream { $0.yield(value) }
    }
}
