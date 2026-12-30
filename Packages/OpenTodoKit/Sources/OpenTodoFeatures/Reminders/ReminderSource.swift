import OpenTodoModel
import OpenTodoRepository

/// Where reminder coordinators read the account's committed local copy.
public protocol ReminderSource: Sendable {
    var reminderRevision: UInt64 { get }
    func reminderChanges() -> AsyncStream<Void>
    func reminderSnapshot() async throws -> ReminderSnapshot
    /// Asked when the snapshot does not have a snoozed reminder: `nil` means that the task could
    /// not be read, so its snooze is kept. Any answer means that the reminder is over.
    func isTaskOpenForSnooze(_ id: TaskID) async -> Bool?
    /// Which tasks a notification may offer to move to tomorrow (issue #44); `nil` for none.
    func reminderMovePolicy() async -> ReminderMovePolicy?
    /// What the notifications of an encrypted account may offer (issue #81). Asked only while
    /// the coordinator keeps content out of them (``ReminderCoordinator/hidesTitles``).
    func protectedReminders() async -> ProtectedReminders
    /// Those of `tasks` that a server restore took out of sight in this account (issue #81). Any
    /// other task is left out, whatever else became of it, and all are when the account's data
    /// cannot be read.
    func tasksHiddenByRestore(among tasks: Set<TaskID>) async -> Set<TaskID>
    /// What the server may ring for in this account, to compare with what is pending
    /// (``ReminderCoverage``); `nil` when that cannot be said. Asked only for an account that
    /// ``ReminderCoordinator/reportCoverage(of:to:)`` names.
    func reminderCoverageBasis() async throws -> ReminderCoverageBasis?
}

extension ReminderSource {
    public var reminderRevision: UInt64 { 0 }
    public func reminderChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    public func isTaskOpenForSnooze(_ id: TaskID) async -> Bool? { nil }
    public func reminderMovePolicy() async -> ReminderMovePolicy? { nil }
    public func protectedReminders() async -> ProtectedReminders { .readOnly }
    public func tasksHiddenByRestore(among tasks: Set<TaskID>) async -> Set<TaskID> { [] }
    public func reminderCoverageBasis() async throws -> ReminderCoverageBasis? { nil }
}

/// Reads the reminders from a ``Repository``'s store query.
///
/// A task assigned to someone else is left out while "Show tasks assigned to others" is off
/// (``OthersTasksFilter``, issue #334): its reminders are not scheduled. This is this
/// client's rule; upstream's reminder rules do not name the assignee.
public struct RepositoryReminderSource: ReminderSource {
    public let repository: any Repository
    private let calendars: CalendarProvider

    public init(repository: any Repository, calendars: CalendarProvider = .system) {
        self.repository = repository
        self.calendars = calendars
    }

    public var reminderRevision: UInt64 { repository.reminderRevision }

    public func reminderChanges() -> AsyncStream<Void> { repository.reminderChanges() }

    public func reminderSnapshot() async throws -> ReminderSnapshot {
        let snapshot = try await repository.reminderSnapshot()
        return await OthersTasksFilter.current(of: repository).visible(snapshot)
    }

    public func reminderMovePolicy() async -> ReminderMovePolicy? {
        ReminderMovePolicy(
            team: await repository.currentTeam(), dayStartMinutes: repository.dayStartMinutes,
            calendar: calendars.current)
    }

    public func protectedReminders() async -> ProtectedReminders { await .current(of: repository) }

    /// Only an account on a server can be restored.
    public func tasksHiddenByRestore(among tasks: Set<TaskID>) async -> Set<TaskID> {
        await (repository as? LiveRepository)?.tasksHiddenByRestore(among: tasks) ?? []
    }

    /// Not filtered: the server also rings for a task that ``OthersTasksFilter`` hides here.
    public func reminderCoverageBasis() async throws -> ReminderCoverageBasis? {
        try await (repository as? LiveRepository)?.reminderCoverageBasis()
    }

    public func isTaskOpenForSnooze(_ id: TaskID) async -> Bool? {
        do {
            return try await repository.currentTask(id).map { !$0.isCompleted && !$0.isDeleted } ?? false
        } catch {
            return nil
        }
    }
}
