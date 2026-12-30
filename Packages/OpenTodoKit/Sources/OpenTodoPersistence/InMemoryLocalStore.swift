import Foundation
import OpenTodoModel

/// A ``LocalStore`` that keeps everything in memory, for tests, previews and Linux.
///
/// It follows exactly the same rules as ``SQLiteLocalStore`` (the shared test suite
/// runs against both). Transactions work on a copy of the state that replaces the
/// current state only when the closure returns, so a thrown error leaves nothing
/// behind. Nothing survives the process.
public actor InMemoryLocalStore: LocalStore {
    typealias FaultInjector = @Sendable (WriteStep) throws -> Void

    private enum Observer: Sendable {
        case spotlight(Calendar, @Sendable () -> Date, AsyncStream<[TaskSummary]>.Continuation)
        case today(Calendar, @Sendable () -> Date, AsyncStream<TodayBuckets>.Continuation)
        case upcoming(Calendar, @Sendable () -> Date, AsyncStream<[UpcomingDay]>.Continuation)
        case counts(Calendar, @Sendable () -> Date, AsyncStream<OpenTaskCounts>.Continuation)
        case completedCounts(AsyncStream<[ProjectID: Int]>.Continuation)
        case inbox(AsyncStream<[TaskItem]>.Continuation)
        case planned(AsyncStream<[TaskItem]>.Continuation)
        case assigned(UserID, AsyncStream<[TaskItem]>.Continuation)
        case projects(AsyncStream<[Project]>.Continuation)
        case project(ProjectID, AsyncStream<[TaskItem]>.Continuation)
        case search(String, AsyncStream<[TaskItem]>.Continuation)
        case sections(ProjectID, AsyncStream<[ProjectSection]>.Continuation)
        case groupedProject(ProjectID, AsyncStream<[SectionGroup]>.Continuation)
        case labels(AsyncStream<[TaskLabel]>.Continuation)
        case labelCounts(AsyncStream<[LabelID: Int]>.Continuation)
        case labelTasks(LabelID, AsyncStream<[TaskItem]>.Continuation)
        case places(AsyncStream<[Place]>.Continuation)
        case reminders(TaskID, AsyncStream<[Reminder]>.Continuation)
        case comments(TaskID, AsyncStream<[TaskComment]>.Continuation)
        case subtaskRows(AsyncStream<[TaskItem]>.Continuation)
        case subtasks(TaskID, AsyncStream<[TaskItem]>.Continuation)
        case subtaskChecklist(TaskID, AsyncStream<[SubtaskChecklist.Row]>.Continuation)
        case visibleTask(TaskID, AsyncStream<TaskItem?>.Continuation)
        case outbox(AsyncStream<OutboxSummary>.Continuation)
        case completedToday(Calendar, Int, @Sendable () -> Date, AsyncStream<[TaskItem]>.Continuation)
        case completed(CompletedScope, Int, AsyncStream<CompletedPage>.Continuation)
        case command(CommandID, AsyncStream<CommandRecord>.Continuation)
    }

    private nonisolated let reminderCache = ReminderSnapshotCache()
    private nonisolated let sectionSignal = CommitSignal()
    private var state: InMemoryState
    private var observers: [UUID: Observer] = [:]
    private let faultInjector: FaultInjector?

    /// - Parameters:
    ///   - deviceID: this installation's device ID.
    ///   - projects: initial projects (for example from `OpenTodoFixtures`).
    ///   - tasks: initial tasks, stored as synced.
    ///   - sections: initial sections, tombstones included.
    ///   - labels: initial labels, tombstones included.
    ///   - places: initial saved locations, tombstones included.
    ///   - reminders: initial reminders, tombstones included.
    public init(
        deviceID: String = SyncCheckpoint.makeDeviceID(),
        projects: [Project] = [],
        tasks: [TaskItem] = [],
        sections: [ProjectSection] = [],
        labels: [TaskLabel] = [],
        places: [Place] = [],
        reminders: [Reminder] = []
    ) {
        self.init(
            deviceID: deviceID, projects: projects, tasks: tasks, sections: sections, labels: labels,
            places: places, reminders: reminders, faultInjector: nil)
    }

    /// For tests: `faultInjector` is called at every ``WriteStep`` and may throw to
    /// simulate a crash at that point.
    init(
        deviceID: String = SyncCheckpoint.makeDeviceID(),
        projects: [Project] = [],
        tasks: [TaskItem] = [],
        sections: [ProjectSection] = [],
        labels: [TaskLabel] = [],
        places: [Place] = [],
        reminders: [Reminder] = [],
        faultInjector: FaultInjector?
    ) {
        var state = InMemoryState(checkpoint: SyncCheckpoint(deviceID: deviceID))
        for project in projects { state.projects[project.id] = project }
        for task in tasks { state.tasks[task.id] = task.normalizedForStorage }
        for section in sections { state.sections[section.id] = section.normalizedForStorage }
        for label in labels { state.labels[label.id] = label.normalizedForStorage }
        for place in places { state.places[place.id] = place.normalizedForStorage }
        for reminder in reminders { state.reminders[reminder.id] = reminder.normalizedForStorage }
        self.state = state
        self.faultInjector = faultInjector
    }

    // MARK: - Transactions

    public func write<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R {
        let transaction = InMemoryTransaction(state: state, faultInjector: faultInjector)
        let result = try body(transaction)
        let next = transaction.state
        let reminderRowsChanged =
            state.reminders != next.reminders || state.tasks != next.tasks
            || state.projects != next.projects || state.projectTombstones != next.projectTombstones
            || state.places != next.places
        let sectionsChanged = state.sections != next.sections
        state = next
        if reminderRowsChanged { reminderCache.invalidate() }
        if sectionsChanged { sectionSignal.send() }
        notify()
        return result
    }

    public func read<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R {
        // A transaction works on a copy of the state, which is dropped here.
        try body(InMemoryTransaction(state: state, faultInjector: nil))
    }

    // MARK: - Snapshot reads

    public func task(_ id: TaskID) -> TaskItem? {
        state.task(id)
    }

    public func todaySnapshot(now: Date, calendar: Calendar) -> TodayBuckets {
        state.today(now: now, calendar: calendar)
    }

    public func upcomingSnapshot(now: Date, calendar: Calendar) -> [UpcomingDay] {
        state.upcoming(now: now, calendar: calendar)
    }

    public func openTaskCountsSnapshot(now: Date, calendar: Calendar) -> OpenTaskCounts {
        state.openTaskCounts(now: now, calendar: calendar)
    }

    public func inboxSnapshot() -> [TaskItem] {
        state.inbox()
    }

    public func plannedSnapshot() -> [TaskItem] {
        state.planned()
    }

    public func assignedSnapshot(to user: UserID) -> [TaskItem] {
        state.assigned(to: user)
    }

    public func projectsSnapshot() -> [Project] {
        state.visibleProjects()
    }

    public func projectSnapshot(_ id: ProjectID) -> [TaskItem] {
        state.projectTasks(id)
    }

    public func searchSnapshot(_ text: String) -> [TaskItem] {
        state.search(text)
    }

    public func sectionsSnapshot(_ projectID: ProjectID) -> [ProjectSection] {
        state.visibleSections(projectID)
    }

    public func groupedProjectSnapshot(_ projectID: ProjectID) -> [SectionGroup] {
        state.groupedProject(projectID)
    }

    public func labelsSnapshot() -> [TaskLabel] {
        state.visibleLabels()
    }

    public func labelTasksSnapshot(_ id: LabelID) -> [TaskItem] {
        state.labelTasks(id)
    }

    public func placesSnapshot() -> [Place] {
        state.visiblePlaces()
    }

    public func remindersSnapshot(of taskID: TaskID) -> [Reminder] {
        state.liveReminders(of: taskID)
    }

    public nonisolated var reminderRevision: UInt64 { reminderCache.revision }

    public nonisolated func reminderChanges() -> AsyncStream<Void> { reminderCache.changes() }

    public nonisolated func sectionChanges() -> AsyncStream<Void> { sectionSignal.stream() }

    public func reminderSnapshot() -> ReminderSnapshot {
        reminderCache.snapshot {
            ReminderSnapshot.collect(
                state.reminders.values,
                task: { id in state.tasks[id].flatMap { state.isListed($0) ? $0 : nil } },
                project: { state.projectTombstones[$0] == nil ? state.projects[$0] : nil },
                place: { id in state.places[id].flatMap { $0.isDeleted ? nil : $0 } })
        }
    }

    public func commentsSnapshot(of taskID: TaskID) -> [TaskComment] {
        state.comments(ofTask: taskID)
    }

    public func visibleTaskSnapshot(_ id: TaskID) -> TaskItem? {
        state.visibleTask(id)
    }

    public func subtasksSnapshot(of taskID: TaskID) -> [TaskItem] {
        state.subtasks(of: taskID)
    }

    public func pendingOps(_ filter: PendingOpFilter, limit: Int?) -> [PendingOp] {
        state.pendingOps(filter, limit: limit)
    }

    public func outboxSummary() -> OutboxSummary {
        state.outboxSummary()
    }

    public func syncCheckpoint() -> SyncCheckpoint {
        state.checkpoint
    }

    public func fieldRegisters() -> [FieldRegister] {
        state.sortedRegisters()
    }

    public func drafts() -> [Draft] {
        state.sortedDrafts()
    }

    public func completedTodaySnapshot(now: Date, calendar: Calendar, dayStartMinutes: Int) -> [TaskItem] {
        state.completedToday(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    public func completedSnapshot(_ scope: CompletedScope, limit: Int) -> CompletedPage {
        state.completed(scope, limit: limit)
    }

    public func commandRecord(_ id: CommandID) throws -> CommandRecord {
        try state.commandRecord(id)
    }

    // MARK: - Observable queries

    public nonisolated func observeSpotlightTasks(
        calendar: Calendar, now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskSummary]> {
        observe { .spotlight(calendar, now, $0) }
    }

    public nonisolated func observeToday(
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<TodayBuckets> {
        observe { .today(calendar, now, $0) }
    }

    public nonisolated func observeUpcoming(
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[UpcomingDay]> {
        observe { .upcoming(calendar, now, $0) }
    }

    public nonisolated func observeOpenTaskCounts(
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<OpenTaskCounts> {
        observe { .counts(calendar, now, $0) }
    }

    public nonisolated func observeCompletedTaskCounts() -> AsyncStream<[ProjectID: Int]> {
        observe { .completedCounts($0) }
    }

    public nonisolated func observeInbox() -> AsyncStream<[TaskItem]> {
        observe { .inbox($0) }
    }

    public nonisolated func observePlanned() -> AsyncStream<[TaskItem]> {
        observe { .planned($0) }
    }

    public nonisolated func observeAssigned(to user: UserID) -> AsyncStream<[TaskItem]> {
        observe { .assigned(user, $0) }
    }

    public nonisolated func observeProjects() -> AsyncStream<[Project]> {
        observe { .projects($0) }
    }

    public nonisolated func observeProject(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        observe { .project(id, $0) }
    }

    public nonisolated func observeSearch(_ text: String) -> AsyncStream<[TaskItem]> {
        observe { .search(text, $0) }
    }

    public nonisolated func observeSections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> {
        observe { .sections(projectID, $0) }
    }

    public nonisolated func observeGroupedProject(_ projectID: ProjectID) -> AsyncStream<[SectionGroup]> {
        observe { .groupedProject(projectID, $0) }
    }

    public nonisolated func observeLabels() -> AsyncStream<[TaskLabel]> {
        observe { .labels($0) }
    }

    public nonisolated func observeLabelCounts() -> AsyncStream<[LabelID: Int]> {
        observe { .labelCounts($0) }
    }

    public nonisolated func observeLabelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        observe { .labelTasks(id, $0) }
    }

    public nonisolated func observePlaces() -> AsyncStream<[Place]> {
        observe { .places($0) }
    }

    public nonisolated func observeReminders(of taskID: TaskID) -> AsyncStream<[Reminder]> {
        observe { .reminders(taskID, $0) }
    }

    public nonisolated func observeComments(of taskID: TaskID) -> AsyncStream<[TaskComment]> {
        observe { .comments(taskID, $0) }
    }

    public nonisolated func observeSubtaskRows() -> AsyncStream<[TaskItem]> {
        observe { .subtaskRows($0) }
    }

    public nonisolated func observeSubtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> {
        observe { .subtasks(taskID, $0) }
    }

    public nonisolated func observeSubtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        observe { .subtaskChecklist(taskID, $0) }
    }

    public nonisolated func observeVisibleTask(_ id: TaskID) -> AsyncStream<TaskItem?> {
        observe { .visibleTask(id, $0) }
    }

    public nonisolated func observeOutbox() -> AsyncStream<OutboxSummary> {
        observe { .outbox($0) }
    }

    public nonisolated func observeCompletedToday(
        calendar: Calendar,
        dayStartMinutes: Int,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskItem]> {
        observe { .completedToday(calendar, dayStartMinutes, now, $0) }
    }

    public nonisolated func observeCompleted(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        observe { .completed(scope, limit, $0) }
    }

    public nonisolated func observeCommandRecord(_ id: CommandID) -> AsyncStream<CommandRecord> {
        observe { .command(id, $0) }
    }

    private nonisolated func observe<Element: Sendable>(
        _ makeObserver: @escaping @Sendable (AsyncStream<Element>.Continuation) -> Observer
    ) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Element.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        let token = UUID()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(token) }
        }
        Task { await self.addObserver(makeObserver(continuation), token: token) }
        return stream
    }

    private func addObserver(_ observer: Observer, token: UUID) {
        observers[token] = observer
        if !send(to: observer) { observers[token] = nil }
    }

    private func removeObserver(_ token: UUID) {
        observers[token] = nil
    }

    private func notify() {
        for (token, observer) in observers where !send(to: observer) {
            observers[token] = nil
        }
    }

    /// Sends the current snapshot. Returns `false` once the stream has terminated.
    private func send(to observer: Observer) -> Bool {
        switch observer {
        case let .spotlight(calendar, now, c):
            isLive(c.yield(state.spotlightTasks(now: now(), calendar: calendar)))
        case let .today(calendar, now, c): isLive(c.yield(state.today(now: now(), calendar: calendar)))
        case let .upcoming(calendar, now, c): isLive(c.yield(state.upcoming(now: now(), calendar: calendar)))
        case let .counts(calendar, now, c):
            isLive(c.yield(state.openTaskCounts(now: now(), calendar: calendar).withoutCompleted))
        case let .completedCounts(c): isLive(c.yield(state.completedTaskCounts()))
        case let .inbox(c): isLive(c.yield(state.inbox()))
        case let .planned(c): isLive(c.yield(state.planned()))
        case let .assigned(user, c): isLive(c.yield(state.assigned(to: user)))
        case let .projects(c): isLive(c.yield(state.visibleProjects()))
        case let .project(id, c): isLive(c.yield(state.projectTasks(id)))
        case let .search(text, c): isLive(c.yield(state.search(text)))
        case let .sections(id, c): isLive(c.yield(state.visibleSections(id)))
        case let .groupedProject(id, c): isLive(c.yield(state.groupedProject(id)))
        case let .labels(c): isLive(c.yield(state.visibleLabels()))
        case let .labelCounts(c): isLive(c.yield(state.labelCounts()))
        case let .labelTasks(id, c): isLive(c.yield(state.labelTasks(id)))
        case let .places(c): isLive(c.yield(state.visiblePlaces()))
        case let .reminders(id, c): isLive(c.yield(state.liveReminders(of: id)))
        case let .comments(id, c): isLive(c.yield(state.comments(ofTask: id)))
        case let .subtaskRows(c): isLive(c.yield(state.subtaskRows()))
        case let .subtasks(id, c): isLive(c.yield(state.subtasks(of: id)))
        case let .subtaskChecklist(id, c): isLive(c.yield(state.subtaskChecklist(of: id)))
        case let .visibleTask(id, c): isLive(c.yield(state.visibleTask(id)))
        case let .outbox(c): isLive(c.yield(state.outboxSummary()))
        case let .completedToday(calendar, dayStartMinutes, now, c):
            isLive(c.yield(state.completedToday(now: now(), calendar: calendar, dayStartMinutes: dayStartMinutes)))
        case let .completed(scope, limit, c): isLive(c.yield(state.completed(scope, limit: limit)))
        case let .command(id, c): isLive(yieldOrFinish(c) { try state.commandRecord(id) })
        }
    }
}

/// `false` once the stream has terminated.
func isLive<T>(_ result: AsyncStream<T>.Continuation.YieldResult) -> Bool {
    if case .terminated = result { return false }
    return true
}

/// Yields `value()`, or finishes the stream when it cannot be read (as the SQLite store's
/// observations do when their query fails).
private func yieldOrFinish<T>(
    _ continuation: AsyncStream<T>.Continuation, _ value: () throws -> T
) -> AsyncStream<T>.Continuation.YieldResult {
    do {
        return continuation.yield(try value())
    } catch {
        continuation.finish()
        return .terminated
    }
}

// MARK: - State

struct RegisterKey: Hashable, Sendable {
    var entity: EntityRef
    var field: String
}

/// Everything an ``InMemoryLocalStore`` holds. A value type, so a transaction works on
/// a copy and commits by assignment.
struct InMemoryState: Sendable {
    var tasks: [TaskID: TaskItem] = [:]
    var projects: [ProjectID: Project] = [:]
    var projectTombstones: [ProjectID: Date] = [:]
    var sections: [SectionID: ProjectSection] = [:]
    var labels: [LabelID: TaskLabel] = [:]
    var places: [PlaceID: Place] = [:]
    var reminders: [ReminderID: Reminder] = [:]
    var comments: [CommentID: TaskComment] = [:]
    var taskAuthors: [TaskID: String] = [:]
    var ops: [OpID: PendingOp] = [:]
    var nextSequence: Int64 = 1
    var registers: [RegisterKey: FieldRegister] = [:]
    var checkpoint: SyncCheckpoint
    var drafts: [DraftID: Draft] = [:]
    var metadata: [String: Data] = [:]

    // MARK: Reads

    func task(_ id: TaskID) -> TaskItem? {
        guard var task = tasks[id] else { return nil }
        task.syncState = QueryLogic.syncState(from: taskStatuses()[id.rawValue] ?? [])
        return task
    }

    /// The task an op counts for in ``QueryLogic/syncState(from:)``: a task's own, or
    /// the task of a stored reminder.
    func owningTask(of op: PendingOp) -> String? {
        switch op.entity.kind {
        case .task: op.entity.id
        case .reminder: reminders[ReminderID(op.entity.id)]?.taskID.rawValue
        default: nil
        }
    }

    /// Statuses of every task's ops, its reminders' ops included, in outbox order,
    /// computed once per query.
    func taskStatuses() -> [String: [PendingOpStatus]] {
        var result: [String: [PendingOpStatus]] = [:]
        for op in ops.values.sorted(by: { $0.sequence < $1.sequence }) {
            guard let task = owningTask(of: op) else { continue }
            result[task, default: []].append(op.status)
        }
        return result
    }

    func withSyncStates(_ list: [TaskItem]) -> [TaskItem] {
        let statuses = taskStatuses()
        return list.map { task in
            var task = task
            task.syncState = QueryLogic.syncState(from: statuses[task.id.rawValue] ?? [])
            return task
        }
    }

    /// Not deleted, and not in a deleted project.
    func isVisible(_ task: TaskItem) -> Bool {
        guard !task.isDeleted else { return false }
        guard let projectID = task.projectID else { return true }
        return projectTombstones[projectID] == nil
    }

    /// Whether the lists, counts, search and reminders have the task, completed or not
    /// (``KeptSubtasks``). They leave out more, each its own.
    func isListed(_ task: TaskItem) -> Bool {
        !KeptSubtasks.contains(task) { id in tasks[id].flatMap { isVisible($0) ? $0 : nil } }
    }

    /// The task, open or completed, when it is visible (``isVisible(_:)``).
    func visibleTask(_ id: TaskID) -> TaskItem? {
        guard let task = task(id), isVisible(task) else { return nil }
        return task
    }

    func spotlightTasks(now: Date, calendar: Calendar) -> [TaskSummary] {
        let names = TaskSummary.projectNames(visibleProjects())
        return tasks.values.compactMap { task in
            guard !task.isCompleted, isVisible(task), isListed(task), !isInArchivedProject(task),
                task.projectID.map({ projects[$0] != nil }) == true || task.isInInbox
                    || TodayBucketing.bucket(for: task, now: now, calendar: calendar) != nil
            else { return nil }
            return TaskSummary(task, projectNames: names)
        }.sorted { $0.id < $1.id }
    }

    /// Every list but the archived project's own and Search leaves out the tasks of
    /// archived projects (owner decision 2026-12-12, issue #418; upstream
    /// web/src/lib/dayLists.ts v1.15.0, `withoutArchived`, for Today and Upcoming).
    func isInArchivedProject(_ task: TaskItem) -> Bool {
        task.projectID.flatMap { projects[$0] }?.isArchived ?? false
    }

    func today(now: Date, calendar: Calendar) -> TodayBuckets {
        let latest = QueryLogic.latestTodayCandidate(now: now, calendar: calendar)
        let candidates = tasks.values.filter { task in
            isVisible(task) && isListed(task) && !task.isCompleted && !isInArchivedProject(task)
                && QueryLogic.isTodayCandidate(task, latest: latest)
        }
        return TodayBucketing.buckets(for: withSyncStates(candidates), now: now, calendar: calendar)
    }

    func upcoming(now: Date, calendar: Calendar) -> [UpcomingDay] {
        let earliest = QueryLogic.earliestUpcomingCandidate(now: now, calendar: calendar)
        let candidates = tasks.values.filter { task in
            isVisible(task) && isListed(task) && !task.isCompleted && !isInArchivedProject(task)
                && QueryLogic.isUpcomingCandidate(task, earliest: earliest)
        }
        return UpcomingGrouping.days(for: withSyncStates(candidates), now: now, calendar: calendar)
    }

    func openTaskCounts(now: Date, calendar: Calendar) -> OpenTaskCounts {
        var counts = OpenTaskCounts.counting(
            tasks.values.filter { isVisible($0) && isListed($0) }, now: now, calendar: calendar,
            archivedProjects: Set(projects.values.lazy.filter(\.isArchived).map(\.id)))
        counts.completedProjects = completedTaskCounts()
        return counts
    }

    func completedTaskCounts() -> [ProjectID: Int] {
        OpenTaskCounts.completedByProject(tasks.values.lazy.filter { self.isVisible($0) })
    }

    func inbox() -> [TaskItem] {
        withSyncStates(
            tasks.values.filter { isVisible($0) && isListed($0) && !$0.isCompleted && $0.isInInbox }
        ).sortedForList()
    }

    /// ``SectorPlan/isPlanned(_:)`` (issue #188).
    func planned() -> [TaskItem] {
        withSyncStates(
            tasks.values.filter {
                isVisible($0) && isListed($0) && SectorPlan.isPlanned($0) && !isInArchivedProject($0)
            }
        ).sortedForList()
    }

    /// Open tasks assigned to `user` (issue #159), however they are planned.
    func assigned(to user: UserID) -> [TaskItem] {
        withSyncStates(
            tasks.values.filter {
                isVisible($0) && isListed($0) && !$0.isCompleted && $0.assigneeID == user && !isInArchivedProject($0)
            }
        ).sortedForList()
    }

    func visibleProjects() -> [Project] {
        projects.values.filter { projectTombstones[$0.id] == nil }.sortedForList()
    }

    func projectTasks(_ id: ProjectID) -> [TaskItem] {
        withSyncStates(
            tasks.values.filter { $0.projectID == id && isVisible($0) && isListed($0) && !$0.isCompleted }
        ).sortedForList()
    }

    /// Not deleted, and the project not deleted.
    func visibleSections(_ projectID: ProjectID) -> [ProjectSection] {
        guard projectTombstones[projectID] == nil else { return [] }
        return SectionGrouping.visibleSections(of: projectID, in: sections.values)
    }

    func groupedProject(_ projectID: ProjectID) -> [SectionGroup] {
        SectionGrouping.groups(of: projectID, tasks: projectTasks(projectID), sections: visibleSections(projectID))
    }

    func visibleLabels() -> [TaskLabel] {
        labels.values.filter { !$0.isDeleted }.sortedForList()
    }

    /// Open tasks carrying a visible label; empty for an unknown or deleted label.
    func labelTasks(_ id: LabelID) -> [TaskItem] {
        guard let label = labels[id], !label.isDeleted else { return [] }
        return withSyncStates(tasks.values.filter { $0.labelIDs.contains(id) && isInLabelLists($0) }).sortedForList()
    }

    /// How many tasks ``labelTasks(_:)`` lists for each visible label.
    func labelCounts() -> [LabelID: Int] {
        var counts: [LabelID: Int] = [:]
        for label in labels.values where !label.isDeleted { counts[label.id] = 0 }
        for task in tasks.values where isInLabelLists(task) {
            // A task that names a label twice is listed once.
            for id in Set(task.labelIDs) { counts[id]? += 1 }
        }
        return counts
    }

    private func isInLabelLists(_ task: TaskItem) -> Bool {
        isVisible(task) && isListed(task) && !task.isCompleted && !isInArchivedProject(task)
    }

    func visiblePlaces() -> [Place] {
        places.values.filter { !$0.isDeleted }.sortedForList()
    }

    func reminders(ofTask taskID: TaskID) -> [Reminder] {
        reminders.values.filter { $0.taskID == taskID }.sortedForList()
    }

    func liveReminders(of taskID: TaskID) -> [Reminder] {
        reminders(ofTask: taskID).filter { !$0.isDeleted }
    }

    func comments(ofTask taskID: TaskID) -> [TaskComment] {
        comments.values.filter { $0.taskID == taskID }.sorted(by: TaskComment.storedOrder)
    }

    /// Direct children in the parent's project, open and completed, not deleted
    /// (``LocalStore/subtasksSnapshot(of:)``).
    func subtaskRows() -> [TaskItem] {
        let children = tasks.values.filter { child in
            guard let id = child.parentID, let parent = tasks[id] else { return false }
            return isVisible(child) && !parent.isDeleted && child.id != id && child.projectID == parent.projectID
        }
        return withSyncStates(children).sortedForList()
    }

    /// ``LocalStore/observeSubtaskChecklist(of:)``
    func subtaskChecklist(of id: TaskID) -> [SubtaskChecklist.Row] {
        guard let task = tasks[id], isVisible(task) else { return [] }
        guard task.isCompleted || !isListed(task) else {
            return subtasks(of: id).map { SubtaskChecklist.Row(task: $0) }
        }
        return SubtaskChecklist.rows(below: id, among: withSyncStates(tasks.values.filter(isVisible)))
    }

    func subtasks(of parentID: TaskID) -> [TaskItem] {
        guard let parent = tasks[parentID], !parent.isDeleted else { return [] }
        let children = tasks.values.filter { task in
            task.parentID == parentID && task.id != parentID && task.projectID == parent.projectID
                && isVisible(task)
        }
        return withSyncStates(children).sortedForList()
    }

    func search(_ text: String) -> [TaskItem] {
        let terms = QueryLogic.searchTerms(text)
        guard !terms.isEmpty else { return [] }
        let matches = tasks.values.filter { isVisible($0) && isListed($0) && QueryLogic.matches($0, terms: terms) }
        return QueryLogic.searchOrder(withSyncStates(matches))
    }

    func pendingOps(_ filter: PendingOpFilter, limit: Int?) -> [PendingOp] {
        let selected = ops.values.filter { op in
            switch filter {
            case .sendable: op.status.isSendable
            case .all: true
            case let .command(id): op.commandID == id
            case let .entity(entity): op.entity == entity
            }
        }.sorted { $0.sequence < $1.sequence }
        if let limit { return Array(selected.prefix(max(0, limit))) }
        return selected
    }

    func outboxSummary() -> OutboxSummary {
        QueryLogic.summary(
            of: ops.values.map { (commandID: $0.commandID, opID: $0.id, status: $0.status) },
            lastSyncedAt: checkpoint.lastSyncedAt
        )
    }

    func sortedRegisters() -> [FieldRegister] {
        registers.values.sorted { ($0.entity, $0.field) < ($1.entity, $1.field) }
    }

    func sortedDrafts() -> [Draft] {
        drafts.values.sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    /// Tasks completed today (``CompletedToday``), without tasks of a deleted project.
    func completedToday(now: Date, calendar: Calendar, dayStartMinutes: Int) -> [TaskItem] {
        let day = CompletedToday.interval(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
        let candidates = tasks.values.filter { task in
            isVisible(task) && !isInArchivedProject(task) && task.completedAt.map(day.contains) == true
        }
        return CompletedToday.tasks(
            withSyncStates(candidates), now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    /// The first `limit` completed tasks in `scope` (``CompletedList``) and how many there
    /// are, without tasks of a deleted project (issues #89, #168).
    func completed(_ scope: CompletedScope, limit: Int) -> CompletedPage {
        // An archived project's completed tasks are on its own screen only (issue #418).
        let candidates = tasks.values.filter { task in
            isVisible(task) && CompletedList.contains(task, in: scope)
                && (scope != .all || !isInArchivedProject(task))
        }
        var page = CompletedList.page(candidates, in: scope, limit: limit)
        page.tasks = withSyncStates(page.tasks)
        return page
    }

    /// The command's ops and recorded outcome (issue #75).
    func commandRecord(_ id: CommandID) throws -> CommandRecord {
        let receipt = try WatchCommandReceipt.decode(metadata[WatchCommandReceipt.key(id)])
        return CommandRecord(
            ops: pendingOps(.command(id), limit: nil),
            outcome: try receipt?.outcome ?? CommandOutcomeLog.decode(metadata[CommandOutcomeLog.key]).outcome(of: id))
    }
}

/// A transaction over a copy of the state.
final class InMemoryTransaction: LocalStoreTransaction {
    var state: InMemoryState
    let faultInjector: InMemoryLocalStore.FaultInjector?

    init(state: InMemoryState, faultInjector: InMemoryLocalStore.FaultInjector?) {
        self.state = state
        self.faultInjector = faultInjector
    }

    func task(_ id: TaskID) throws -> TaskItem? { state.task(id) }
    func project(_ id: ProjectID) throws -> Project? { state.projects[id] }
    func projectDeletedAt(_ id: ProjectID) throws -> Date? { state.projectTombstones[id] }
    func liveProjects() throws -> [Project] {
        state.projects.values.filter { state.projectTombstones[$0.id] == nil }
    }
    func projectsWithDeletionDates() throws -> [(project: Project, deletedAt: Date?)] {
        state.projects.values.map { ($0, state.projectTombstones[$0.id]) }
    }
    func trashTasks(includingLiveChildren: Bool) throws -> [TaskItem] {
        state.tasks.values.filter { $0.isDeleted || (includingLiveChildren && $0.parentID != nil) }
    }
    func listedTrashTasks() throws -> [TaskItem] {
        try trashTasks(includingLiveChildren: false)
    }
    func tasks(inSection id: SectionID) throws -> [TaskItem] {
        state.tasks.values.filter { !$0.isDeleted && $0.sectionID == id }.compactMap { state.task($0.id) }
    }
    func tasks(carryingLabel id: LabelID) throws -> [TaskItem] {
        state.tasks.values.filter { !$0.isDeleted && $0.labelIDs.contains(id) }.compactMap { state.task($0.id) }
    }
    func section(_ id: SectionID) throws -> ProjectSection? { state.sections[id] }
    func allSections() throws -> [ProjectSection] { Array(state.sections.values) }
    func label(_ id: LabelID) throws -> TaskLabel? { state.labels[id] }
    func allLabels() throws -> [TaskLabel] { Array(state.labels.values) }
    func place(_ id: PlaceID) throws -> Place? { state.places[id] }
    func allPlaces() throws -> [Place] { Array(state.places.values) }
    func reminder(_ id: ReminderID) throws -> Reminder? { state.reminders[id] }
    func reminders(ofTask taskID: TaskID) throws -> [Reminder] { state.reminders(ofTask: taskID) }
    func liveReminders() throws -> [Reminder] { state.reminders.values.filter { !$0.isDeleted } }
    func comment(_ id: CommentID) throws -> TaskComment? { state.comments[id] }
    func comments(ofTask taskID: TaskID) throws -> [TaskComment] {
        state.comments(ofTask: taskID)
    }

    func taskAuthor(_ id: TaskID) throws -> String? { state.taskAuthors[id] }
    func pendingOp(_ id: OpID) throws -> PendingOp? { state.ops[id] }

    func pendingOps(_ filter: PendingOpFilter, limit: Int?) throws -> [PendingOp] {
        state.pendingOps(filter, limit: limit)
    }

    func fieldRegister(_ entity: EntityRef, field: String) throws -> FieldRegister? {
        state.registers[RegisterKey(entity: entity, field: field)]
    }

    func fieldRegisters() throws -> [FieldRegister] { state.sortedRegisters() }

    func fieldRegisters(of entity: EntityRef) throws -> [FieldRegister] {
        state.registers.values.filter { $0.entity == entity }.sorted { $0.field < $1.field }
    }

    func fieldRegisters(kind: EntityKind, field: String) throws -> [FieldRegister] {
        state.registers.values.filter { $0.entity.kind == kind && $0.field == field }.sorted { $0.entity < $1.entity }
    }

    func syncCheckpoint() throws -> SyncCheckpoint { state.checkpoint }
    func syncMetadata(_ key: String) throws -> Data? { state.metadata[key] }
    func drafts() throws -> [Draft] { state.sortedDrafts() }

    func upsertTask(_ task: TaskItem) throws {
        state.tasks[task.id] = task.normalizedForStorage
    }

    func upsertProject(_ project: Project) throws {
        state.projects[project.id] = project
    }

    func setProjectDeletedAt(_ id: ProjectID, _ deletedAt: Date?) throws {
        guard state.projects[id] != nil else { return }
        state.projectTombstones[id] = deletedAt?.millisecondPrecision
    }

    func removeTask(_ id: TaskID) throws {
        state.tasks[id] = nil
    }

    func removeProject(_ id: ProjectID) throws {
        state.projects[id] = nil
        state.projectTombstones[id] = nil
    }

    func upsertSection(_ section: ProjectSection) throws {
        state.sections[section.id] = section.normalizedForStorage
    }

    func removeSection(_ id: SectionID) throws {
        state.sections[id] = nil
    }

    func upsertLabel(_ label: TaskLabel) throws {
        state.labels[label.id] = label.normalizedForStorage
    }

    func removeLabel(_ id: LabelID) throws {
        state.labels[id] = nil
    }

    func upsertPlace(_ place: Place) throws {
        state.places[place.id] = place.normalizedForStorage
    }

    func removePlace(_ id: PlaceID) throws {
        state.places[id] = nil
    }

    func upsertReminder(_ reminder: Reminder) throws {
        state.reminders[reminder.id] = reminder.normalizedForStorage
    }

    func removeReminder(_ id: ReminderID) throws {
        state.reminders[id] = nil
    }

    func upsertComment(_ comment: TaskComment) throws {
        state.comments[comment.id] = comment.normalizedForStorage
    }

    func removeComment(_ id: CommentID) throws {
        state.comments[id] = nil
    }

    func setTaskAuthor(_ id: TaskID, _ accountID: String?) throws {
        state.taskAuthors[id] = accountID
    }

    func insertPendingOp(_ op: PendingOp) throws -> PendingOp {
        guard state.ops[op.id] == nil else { throw LocalStoreError.duplicateOpID(op.id) }
        var op = op
        op.sequence = state.nextSequence
        state.nextSequence += 1
        state.ops[op.id] = op
        return op
    }

    func removePendingOps(_ ids: [OpID]) throws {
        for id in ids { state.ops[id] = nil }
    }

    func setStatus(_ status: PendingOpStatus, ofOps ids: [OpID]) throws {
        for id in ids { state.ops[id]?.status = status }
    }

    func incrementAttempts(ofOps ids: [OpID]) throws {
        for id in ids { state.ops[id]?.attempts += 1 }
    }

    func writeFieldRegister(_ register: FieldRegister) throws {
        state.registers[RegisterKey(entity: register.entity, field: register.field)] = register
    }

    func removeFieldRegisters(of entity: EntityRef) throws {
        state.registers = state.registers.filter { $0.key.entity != entity }
    }

    func setSyncCheckpoint(_ checkpoint: SyncCheckpoint) throws {
        var checkpoint = checkpoint
        checkpoint.lastSyncedAt = checkpoint.lastSyncedAt?.millisecondPrecision
        state.checkpoint = checkpoint
    }

    func setSyncMetadata(_ value: Data?, for key: String) throws {
        state.metadata[key] = value
    }

    func setTimestamp(_ ts: Int64, ofOps ids: [OpID]) throws {
        for id in ids { state.ops[id]?.ts = ts }
    }

    func saveDraft(_ draft: Draft) throws {
        state.drafts[draft.id] = draft
    }

    func removeDraft(_ id: DraftID) throws {
        state.drafts[id] = nil
    }

    func checkpoint(_ step: WriteStep) throws {
        try faultInjector?(step)
    }
}
