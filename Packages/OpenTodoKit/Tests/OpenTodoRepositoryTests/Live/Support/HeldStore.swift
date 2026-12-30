import Foundation
import OpenTodoAPI
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoPersistence
@testable import OpenTodoRepository

/// A point that, once armed, stops the next arrival until the test lets it go on or fail:
/// a slow write or request, without sleeping.
actor Hold {
    private var isArmed = false
    private var skips = 0
    private var arrival = AsyncStream<Void>.makeStream()
    private var held: CheckedContinuation<(any Error)?, Never>?

    /// Stops the next arrival after `skipping` others.
    func arm(skipping: Int = 0) {
        isArmed = true
        skips = skipping
        arrival = AsyncStream<Void>.makeStream()
    }

    /// Waits here when armed, then throws the failure the test chose. A task that was
    /// cancelled meanwhile stops, as a database write or request that has not begun.
    func pass() async throws {
        guard isArmed else { return }
        guard skips == 0 else {
            skips -= 1
            return
        }
        isArmed = false
        arrival.continuation.finish()
        if let failure = await withCheckedContinuation({ held = $0 }) { throw failure }
        try Task.checkCancellation()
    }

    /// A missing arrival must not keep the test alive past its time limit.
    func reached() async throws {
        var iterator = arrival.stream.makeAsyncIterator()
        _ = await iterator.next()
        try Task.checkCancellation()
    }

    /// Ends ``reached()`` without an arrival, when what was to arrive has ended before it.
    func skip() {
        isArmed = false
        arrival.continuation.finish()
    }

    /// Lets the waiting arrival go on, or fail with `failure`.
    func release(failing failure: (any Error)? = nil) {
        held?.resume(returning: failure)
        held = nil
    }
}

/// `base`, with its writes passing ``hold`` first, and what a change of a list reads once before it
/// writes passing ``reads``. A task and the projects pass ``around`` before and after they are read.
final class HeldStore: LocalStore {
    let base: any LocalStore
    let hold = Hold()
    let reads = Hold()
    let around = Hold()

    init(_ base: any LocalStore) {
        self.base = base
    }

    func write<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R {
        try await hold.pass()
        return try await base.write(body)
    }

    func read<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R {
        try await base.read(body)
    }

    func task(_ id: TaskID) async throws -> TaskItem? { try await base.task(id) }
    func visibleTaskSnapshot(_ id: TaskID) async throws -> TaskItem? {
        try await reads.pass()
        try await around.pass()
        let task = try await base.visibleTaskSnapshot(id)
        try await around.pass()
        return task
    }
    func todaySnapshot(now: Date, calendar: Calendar) async throws -> TodayBuckets {
        try await base.todaySnapshot(now: now, calendar: calendar)
    }
    func upcomingSnapshot(now: Date, calendar: Calendar) async throws -> [UpcomingDay] {
        try await base.upcomingSnapshot(now: now, calendar: calendar)
    }
    func openTaskCountsSnapshot(now: Date, calendar: Calendar) async throws -> OpenTaskCounts {
        try await base.openTaskCountsSnapshot(now: now, calendar: calendar)
    }
    func inboxSnapshot() async throws -> [TaskItem] { try await base.inboxSnapshot() }
    func plannedSnapshot() async throws -> [TaskItem] { try await base.plannedSnapshot() }
    func assignedSnapshot(to user: UserID) async throws -> [TaskItem] { try await base.assignedSnapshot(to: user) }
    func projectsSnapshot() async throws -> [Project] {
        try await reads.pass()
        try await around.pass()
        let projects = try await base.projectsSnapshot()
        try await around.pass()
        return projects
    }
    func projectSnapshot(_ id: ProjectID) async throws -> [TaskItem] { try await base.projectSnapshot(id) }
    func searchSnapshot(_ text: String) async throws -> [TaskItem] { try await base.searchSnapshot(text) }
    func sectionsSnapshot(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try await base.sectionsSnapshot(projectID)
    }
    func groupedProjectSnapshot(_ projectID: ProjectID) async throws -> [SectionGroup] {
        try await base.groupedProjectSnapshot(projectID)
    }
    func labelsSnapshot() async throws -> [TaskLabel] { try await base.labelsSnapshot() }
    func labelTasksSnapshot(_ id: LabelID) async throws -> [TaskItem] { try await base.labelTasksSnapshot(id) }
    func placesSnapshot() async throws -> [Place] { try await base.placesSnapshot() }
    func remindersSnapshot(of taskID: TaskID) async throws -> [Reminder] {
        try await base.remindersSnapshot(of: taskID)
    }
    func reminderSnapshot() async throws -> ReminderSnapshot { try await base.reminderSnapshot() }
    var reminderRevision: UInt64 { base.reminderRevision }
    func reminderChanges() -> AsyncStream<Void> { base.reminderChanges() }
    func sectionChanges() -> AsyncStream<Void> { base.sectionChanges() }
    func commentsSnapshot(of taskID: TaskID) async throws -> [TaskComment] {
        try await base.commentsSnapshot(of: taskID)
    }
    func subtasksSnapshot(of taskID: TaskID) async throws -> [TaskItem] {
        try await reads.pass()
        return try await base.subtasksSnapshot(of: taskID)
    }
    func pendingOps(_ filter: PendingOpFilter, limit: Int?) async throws -> [PendingOp] {
        try await base.pendingOps(filter, limit: limit)
    }
    func outboxSummary() async throws -> OutboxSummary { try await base.outboxSummary() }
    func syncCheckpoint() async throws -> SyncCheckpoint { try await base.syncCheckpoint() }
    func fieldRegisters() async throws -> [FieldRegister] { try await base.fieldRegisters() }
    func drafts() async throws -> [Draft] { try await base.drafts() }
    func completedTodaySnapshot(now: Date, calendar: Calendar, dayStartMinutes: Int) async throws -> [TaskItem] {
        try await base.completedTodaySnapshot(now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
    }
    func completedSnapshot(_ scope: CompletedScope, limit: Int) async throws -> CompletedPage {
        try await base.completedSnapshot(scope, limit: limit)
    }
    func commandRecord(_ id: CommandID) async throws -> CommandRecord { try await base.commandRecord(id) }

    func observeTodayRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<TodayBuckets> {
        base.observeTodayRows(calendar: calendar, now: now)
    }
    func observeUpcomingRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[UpcomingDay]> {
        base.observeUpcomingRows(calendar: calendar, now: now)
    }
    func observeInboxRows() -> AsyncStream<[TaskItem]> { base.observeInboxRows() }
    func observeProjectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.observeProjectRows(id) }
    func observeGroupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]> {
        base.observeGroupedProjectRows(id)
    }
    func observeSearchRows(_ text: String) -> AsyncStream<[TaskItem]> { base.observeSearchRows(text) }
    func observeSpotlightTasks(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[TaskSummary]> {
        base.observeSpotlightTasks(calendar: calendar, now: now)
    }
    func observeToday(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<TodayBuckets> {
        base.observeToday(calendar: calendar, now: now)
    }
    func observeUpcoming(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[UpcomingDay]> {
        base.observeUpcoming(calendar: calendar, now: now)
    }
    func observeOpenTaskCounts(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<OpenTaskCounts> {
        base.observeOpenTaskCounts(calendar: calendar, now: now)
    }
    func observeCompletedTaskCounts() -> AsyncStream<[ProjectID: Int]> { base.observeCompletedTaskCounts() }
    func observeInbox() -> AsyncStream<[TaskItem]> { base.observeInbox() }
    func observePlanned() -> AsyncStream<[TaskItem]> { base.observePlanned() }
    func observeAssigned(to user: UserID) -> AsyncStream<[TaskItem]> { base.observeAssigned(to: user) }
    func observeProjects() -> AsyncStream<[Project]> { base.observeProjects() }
    func observeProject(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.observeProject(id) }
    func observeSearch(_ text: String) -> AsyncStream<[TaskItem]> { base.observeSearch(text) }
    func observeSections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.observeSections(projectID) }
    func observeGroupedProject(_ projectID: ProjectID) -> AsyncStream<[SectionGroup]> {
        base.observeGroupedProject(projectID)
    }
    func observeLabels() -> AsyncStream<[TaskLabel]> { base.observeLabels() }
    func observeLabelCounts() -> AsyncStream<[LabelID: Int]> { base.observeLabelCounts() }
    func observeLabelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.observeLabelTasks(id) }
    func observePlaces() -> AsyncStream<[Place]> { base.observePlaces() }
    func observeReminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.observeReminders(of: taskID) }
    func observeComments(of taskID: TaskID) -> AsyncStream<[TaskComment]> { base.observeComments(of: taskID) }
    func observeSubtaskRows() -> AsyncStream<[TaskItem]> { base.observeSubtaskRows() }
    func observeSubtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.observeSubtasks(of: taskID) }
    func observeSubtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        base.observeSubtaskChecklist(of: taskID)
    }
    func observeVisibleTask(_ id: TaskID) -> AsyncStream<TaskItem?> { base.observeVisibleTask(id) }
    func observeOutbox() -> AsyncStream<OutboxSummary> { base.observeOutbox() }
    func observeCompletedToday(
        calendar: Calendar, dayStartMinutes: Int, now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskItem]> {
        base.observeCompletedToday(calendar: calendar, dayStartMinutes: dayStartMinutes, now: now)
    }
    func observeCompleted(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.observeCompleted(scope, limit: limit)
    }
    func observeCommandRecord(_ id: CommandID) -> AsyncStream<CommandRecord> { base.observeCommandRecord(id) }
    func observeDataHealth() -> AsyncStream<LocalDataHealth> { base.observeDataHealth() }
    func retryFailedReads() { base.retryFailedReads() }
}

/// The fake server, with its occurrence actions (`POST …/occurrences/…`) passing ``hold``
/// first.
struct HeldOccurrences: HTTPTransport {
    let server: FakeServer
    let hold = Hold()
    let syncHold = Hold()

    func send(_ request: HTTPRequest) async throws -> HTTPResponse {
        if request.url.path == "/api/v1/sync" { try await syncHold.pass() }
        if request.method == .post, request.url.path.contains("/occurrences/") { try await hold.pass() }
        return try await server.send(request)
    }
}

extension Harness {
    /// A second repository on this harness' store (or `store`) and server, sending through
    /// `transport` (the server when `nil`).
    func repository(store: (any LocalStore)? = nil, transport: (any HTTPTransport)? = nil) -> LiveRepository {
        let configuration = ServerConfiguration(baseURL: URL(string: "https://opentodo.example.com")!)!
        let client = OpenTodoClient(
            server: configuration, transport: transport ?? server,
            auth: OpenTodoTokenAuth(token: "ot_test_token_not_real"), retryPolicy: .default,
            environment: ClientEnvironment(now: { Fixtures.referenceDate }, jitter: { 0.5 }, sleep: { _ in }))
        return LiveRepository(
            store: store ?? self.store, client: client, clock: clock.clock, calendar: Fixtures.referenceCalendar,
            options: LiveRepository.Options(autoSync: false, jitter: { 0.5 }))
    }
}
