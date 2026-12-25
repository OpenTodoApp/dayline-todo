import Foundation
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
@testable import OpenTodoFeatures

/// A fixture repository whose writes fail where `fails` says, as if the database could
/// not be written (or with `error`): for a create, or one subtask of a cascade (issue #37).
/// `beforeWrite` runs first and can hold a write (two intakes at once, audit VC-2).
/// Everything else is the fixture's.
struct FailingWritesRepository: Repository {
    let base: FixtureRepository
    /// Whether a command fails; read on every `perform`, so a test can change its mind.
    let fails: @Sendable (Command) -> Bool
    /// What a failing command throws: by default as if the database could not be written.
    let error: any Error & Sendable
    /// Awaited before every write.
    let beforeWrite: @Sendable (Command) async -> Void
    let beforeLinkChange: @Sendable () async throws -> Void
    /// Awaited after a task was read, before the reader gets it.
    let afterRead: @Sendable (TaskID) async -> Void
    /// Awaited before an editor learns what is kept aside under a task's ID (issue #81).
    let beforeWithheldKeys: @Sendable (TaskID) async -> Void
    /// Awaited after the projects were read once, before the reader gets them; what it throws
    /// fails the read.
    let afterProjects: @Sendable () async throws -> Void
    let failsUndo: @Sendable (CommandID) -> Bool
    /// Whether reading a task, its subtasks or what is kept aside under its ID fails, with `error`.
    let failsRead: @Sendable (TaskID) -> Bool
    /// Whether a structure change fails, with `error`; `nil` for a repository without them.
    let failsStructure: (@Sendable (StructureCommand) -> Bool)?
    /// The status says that the account never synced on this device.
    let hasNeverSynced: Bool
    /// What a server restore had kept aside (issue #81), next to the projects as they are listed.
    let restoreMark: RestoreMark
    /// A restore can change the mark without changing the fixture's rows.
    var projectListings: (@Sendable () -> AsyncStream<ListedProjects>)?

    init(
        base: FixtureRepository, error: any Error & Sendable = AppError.offline,
        beforeWrite: @escaping @Sendable (Command) async -> Void = { _ in },
        beforeLinkChange: @escaping @Sendable () async throws -> Void = {},
        afterRead: @escaping @Sendable (TaskID) async -> Void = { _ in },
        beforeWithheldKeys: @escaping @Sendable (TaskID) async -> Void = { _ in },
        afterProjects: @escaping @Sendable () async throws -> Void = {},
        failsUndo: @escaping @Sendable (CommandID) -> Bool = { _ in false },
        failsRead: @escaping @Sendable (TaskID) -> Bool = { _ in false },
        failsStructure: (@Sendable (StructureCommand) -> Bool)? = nil, hasNeverSynced: Bool = false,
        restoreMark: RestoreMark = RestoreMark(),
        fails: @escaping @Sendable (Command) -> Bool
    ) {
        self.base = base
        self.error = error
        self.beforeWrite = beforeWrite
        self.beforeLinkChange = beforeLinkChange
        self.afterRead = afterRead
        self.beforeWithheldKeys = beforeWithheldKeys
        self.afterProjects = afterProjects
        self.failsUndo = failsUndo
        self.failsRead = failsRead
        self.failsStructure = failsStructure
        self.hasNeverSynced = hasNeverSynced
        self.restoreMark = restoreMark
        self.fails = fails
    }

    func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision] {
        try await base.completionRevisions(of: ids)
    }

    func perform(_ command: Command) async throws -> CommandID {
        await beforeWrite(command)
        if fails(command) { throw error }
        return try await base.perform(command)
    }

    func perform(_ command: Command, on opened: OpenedTask) async throws -> CommandID? {
        await beforeWrite(command)
        if fails(command) || failsRead(opened.id) { throw error }
        return try await base.perform(command, on: opened)
    }

    func perform(_ command: StructureCommand) async throws -> CommandID {
        guard let failsStructure else { throw StructureError.notAllowed }
        if failsStructure(command) { throw error }
        return try await base.perform(command)
    }

    func refusedStructureChanges() -> AsyncStream<[RefusedStructureChange]> { base.refusedStructureChanges() }
    func dismissRefusedStructureChange(_ id: CommandID) async {
        await base.dismissRefusedStructureChange(id)
    }

    func currentTask(_ id: TaskID) async throws -> TaskItem? {
        if failsRead(id) { throw error }
        let task = try await base.currentTask(id)
        await afterRead(id)
        return task
    }

    func currentSubtasks(of taskID: TaskID) async throws -> [TaskItem] {
        if failsRead(taskID) { throw error }
        return try await base.currentSubtasks(of: taskID)
    }

    func currentProjects() async throws -> [Project] {
        let projects = try await base.currentProjects()
        try await afterProjects()
        return projects
    }

    func currentAppLinks() async throws -> AppLinkSettings { try await base.currentAppLinks() }

    func changeAppLinks(_ change: AppLinkChange) async throws {
        try await beforeLinkChange()
        try await base.changeAppLinks(change)
    }

    func today() -> AsyncStream<TodayBuckets> { base.today() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func listedProjects() -> AsyncStream<ListedProjects> {
        if let projectListings { return projectListings() }
        let mark = restoreMark
        return base.projects().mapDistinct { ListedProjects(projects: $0, mark: mark) }
    }
    func team() -> AsyncStream<Team> { base.team() }
    func reminderChanges() -> AsyncStream<Void> { base.reminderChanges() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> {
        guard hasNeverSynced else { return base.status() }
        return AsyncStream { $0.yield(RepositoryStatus()) }
    }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
    func undo(_ commandID: CommandID) async throws -> CommandID {
        if failsUndo(commandID) { throw error }
        return try await base.undo(commandID)
    }
    func retryFailed() async { await base.retryFailed() }
    func withheldKeys(of id: TaskID) async throws -> Set<String> {
        await beforeWithheldKeys(id)
        if failsRead(id) { throw error }
        return try await base.withheldKeys(of: id)
    }
    func undoReachChanges() -> AsyncStream<Void> { base.undoReachChanges() }
    func undosOutOfReach(among steps: Set<CommandID>) async throws -> Set<CommandID> {
        try await base.undosOutOfReach(among: steps)
    }
    func isKeptAway(tasks: Set<TaskID>, projects: Set<ProjectID>, since mark: RestoreMark) async throws -> Bool {
        if tasks.contains(where: failsRead) { throw error }
        return try await base.isKeptAway(tasks: tasks, projects: projects, since: mark)
    }
    func performUnlessKeptAway(
        _ command: Command, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        await beforeWrite(command)
        if fails(command) { throw error }
        return try await base.performUnlessKeptAway(command, since: mark, on: opened)
    }
}

/// The tasks whose writes fail, changeable while a test runs (a failure that clears, as
/// after the database can be written again).
final class FailingTasks: Sendable {
    private let ids: Mutex<Set<TaskID>>

    init(_ ids: Set<TaskID>) {
        self.ids = Mutex(ids)
    }

    func contains(_ id: TaskID) -> Bool { ids.withLock { $0.contains(id) } }
    func clear() { ids.withLock { $0.removeAll() } }
}

/// Two open subtasks, `child-a` and `child-b` (in that order), of the sample task `parentID`, in
/// its project: a cascade whose second write can be made to fail (issue #37).
func twoSubtasks(of parentID: TaskID, at date: Date) -> [TaskItem] {
    let parent = Fixtures.sample(.english).tasks.first { $0.id == parentID }
    return ["child-a", "child-b"].enumerated().map { index, id in
        TaskItem(
            id: TaskID(id), title: "Subtask \(index + 1)", projectID: parent?.projectID, parentID: parentID,
            createdAt: date, position: Double(index + 1))
    }
}

/// Holds the writes that come to it until the test opens it, and tells the test when the
/// first one is there: a deterministic point inside a running intake.
actor WriteGate {
    private var isOpen = false
    private var hasArrival = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var watchers: [CheckedContinuation<Void, Never>] = []

    /// Waits here until ``open()``.
    func pass() async {
        hasArrival = true
        for watcher in watchers { watcher.resume() }
        watchers.removeAll()
        guard !isOpen else { return }
        await withCheckedContinuation { held.append($0) }
    }

    /// Returns once a write is held at the gate (or has passed it).
    func reached() async {
        guard !hasArrival else { return }
        await withCheckedContinuation { watchers.append($0) }
    }

    func open() {
        isOpen = true
        for write in held { write.resume() }
        held.removeAll()
    }
}
