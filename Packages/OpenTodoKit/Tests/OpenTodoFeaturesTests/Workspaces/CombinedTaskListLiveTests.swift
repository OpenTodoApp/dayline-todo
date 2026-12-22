import Foundation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Synchronization
import Testing

private let personal = Workspace(id: "ws-personal", name: "Personal", isDefault: true, role: "owner")
private let work = Workspace(id: "ws-work", name: "Work", role: "owner")
private let now = Fixtures.referenceDate
private let calendar = Fixtures.referenceCalendar

/// The all-day due date `days` after the reference day.
private func due(in days: Int) -> Due {
    .allDay(CalendarDay(calendar.date(byAdding: .day, value: days, to: now)!, in: calendar))
}

/// A parent in Work that Today does not list, with a subtask due today that follows it, and
/// a task of Work's own. Servers made from this share every ID.
private func makeServer(_ prefix: String) -> FixtureRepository {
    FixtureRepository(
        tasks: [
            parent(prefix, in: "ws-work"),
            TaskItem(
                id: "child", title: "\(prefix) child", due: due(in: 0), parentID: "parent", createdAt: now,
                position: 1),
            TaskItem(
                id: "own", title: "\(prefix) own", due: due(in: 0), workspaceID: "ws-work", createdAt: now,
                position: 2),
        ],
        calendar: calendar, now: { now }, workspaces: [personal, work])
}

private func parent(_ prefix: String, in workspace: WorkspaceID?) -> TaskItem {
    TaskItem(id: "parent", title: "\(prefix) parent", workspaceID: workspace, createdAt: now)
}

/// The next rows with exactly these IDs, skipping others; `nil` when the stream ends first.
private func next(
    _ iterator: inout AsyncStream<[TaskItem]>.Iterator, _ ids: Set<TaskID>
) async -> [TaskItem]? {
    while let rows = await iterator.next() {
        if Set(rows.map(\.id)) == ids { return rows }
    }
    return nil
}

@Suite("Combined task lists: live changes (issue #58)", .timeLimit(.minutes(1)))
struct CombinedTaskListLiveTests {
    @Test("A subtask follows its unlisted parent to another workspace though its own list never changes")
    func parentMoves() async {
        let base = makeServer("A")
        let server = QuietTodayRepository(base, today: await base.todaySnapshot())
        var inWork = CombinedTaskList.rows(.today, repository: server, workspace: "ws-work").makeAsyncIterator()
        var inPersonal = CombinedTaskList.rows(.today, repository: server, workspace: "ws-personal")
            .makeAsyncIterator()
        #expect(await next(&inWork, ["child", "own"]) != nil)
        #expect(await next(&inPersonal, []) != nil)

        await base.receiveRevision(parent("A", in: nil))

        #expect(await next(&inWork, ["own"]) != nil)
        #expect(await next(&inPersonal, ["child"]) != nil)
    }

    @Test("A parent that cannot be read holds up neither the other rows nor a revocation")
    func unreadableParent() async {
        let base = makeServer("A")
        let server = QuietTodayRepository(base, today: await base.todaySnapshot(), unreadable: ["parent"])
        var rows = CombinedTaskList.rows(.today, repository: server, workspace: "ws-work").makeAsyncIterator()
        #expect(await rows.next()?.map(\.id) == ["own"])

        await base.setWorkspaces([personal])

        #expect(await rows.next() == [])
    }

    @Test("An unread parent does not put its subtask in the default workspace")
    func unreadableParentInDefault() async {
        let base = makeServer("A")
        let server = QuietTodayRepository(base, today: await base.todaySnapshot(), unreadable: ["parent"])
        var rows = CombinedTaskList.rows(.today, repository: server, workspace: "ws-personal").makeAsyncIterator()
        #expect(await rows.next() == [])
    }

    @Test("Edits and a revocation on one server leave the same IDs on another server alone")
    func collidingIDsLive() async throws {
        let a = makeServer("A")
        let b = makeServer("B")
        var fromA = CombinedTaskList.rows(.today, repository: a, workspace: "ws-work").makeAsyncIterator()
        var fromB = CombinedTaskList.rows(.today, repository: b, workspace: "ws-work").makeAsyncIterator()
        #expect(await next(&fromA, ["child", "own"])?.map(\.title) == ["A child", "A own"])
        #expect(await next(&fromB, ["child", "own"])?.map(\.title) == ["B child", "B own"])

        await a.receiveRevision(parent("A", in: nil))
        #expect(await next(&fromA, ["own"])?.map(\.title) == ["A own"])
        await a.setWorkspaces([personal])
        #expect(await next(&fromA, []) != nil)

        // The next change of B is B's own: nothing of A's came before it.
        try await b.perform(.complete(id: .generate(), taskID: "own", completedAt: now))
        #expect(await fromB.next()?.map(\.title) == ["B child"])
    }

    @Test("Cancelling a list ends its observation of the parents")
    @MainActor
    func cancellationEndsParents() async {
        let base = makeServer("A")
        let server = QuietTodayRepository(base, today: await base.todaySnapshot())
        let stream = CombinedTaskList.rows(.today, repository: server, workspace: "ws-work")
        let reader = Task { for await _ in stream {} }
        #expect(await eventually { server.observedTasks == ["parent"] })
        reader.cancel()
        await reader.value
        #expect(await eventually { server.observedTasks.isEmpty })
    }

    @Test("A completed occurrence moves the series on in Upcoming: still one row, on its server only")
    func recurringUpcoming() async throws {
        func server(_ prefix: String) async -> FixtureRepository {
            let repository = FixtureRepository(
                tasks: [
                    TaskItem(
                        id: "series", title: "\(prefix) series", due: due(in: 1), workspaceID: "ws-work",
                        createdAt: now, serverFacts: TaskServerFacts(recurrence: "every day")),
                    TaskItem(
                        id: "once", title: "\(prefix) once", due: due(in: 2), workspaceID: "ws-work",
                        createdAt: now),
                ],
                calendar: calendar, now: { now }, workspaces: [personal, work])
            await repository.setOccurrenceDates([due(in: 1).date, due(in: 3).date], of: "series")
            return repository
        }
        let a = await server("A")
        let b = await server("B")
        var fromA = CombinedTaskList.rows(.upcoming, repository: a, workspace: "ws-work").makeAsyncIterator()
        var fromB = CombinedTaskList.rows(.upcoming, repository: b, workspace: "ws-work").makeAsyncIterator()
        #expect(await fromA.next()?.map(\.id) == ["series", "once"])
        #expect(await fromB.next()?.map(\.id) == ["series", "once"])

        try await a.actOnOccurrence(
            OccurrenceAction(kind: .complete, seriesID: "series", date: due(in: 1).date, at: now))

        let moved = await fromA.next()
        #expect(moved?.map(\.id) == ["once", "series"])
        #expect(moved?.last?.due?.date == due(in: 3).date)
        #expect(await b.taskSnapshot("series")?.due?.date == due(in: 1).date)
    }
}

/// `base`, whose Today rows never change after the first value, like the live repository
/// when a change touches no listed row. The tasks in `unreadable` never yield. Names the
/// tasks being observed.
private final class QuietTodayRepository: Repository {
    let base: FixtureRepository
    private let buckets: TodayBuckets
    private let unreadable: Set<TaskID>
    private let observed = Mutex<[UUID: TaskID]>([:])

    init(_ base: FixtureRepository, today: TodayBuckets, unreadable: Set<TaskID> = []) {
        self.base = base
        buckets = today
        self.unreadable = unreadable
    }

    var observedTasks: Set<TaskID> { observed.withLock { Set($0.values) } }

    func today() -> AsyncStream<TodayBuckets> {
        let (stream, continuation) = AsyncStream.makeStream(of: TodayBuckets.self)
        continuation.yield(buckets)
        return stream
    }

    func task(_ id: TaskID) -> AsyncStream<TaskItem?> {
        let (stream, continuation) = AsyncStream.makeStream(of: TaskItem?.self)
        let token = UUID()
        observed.withLock { $0[token] = id }
        let source: AsyncStream<TaskItem?>? = unreadable.contains(id) ? nil : base.task(id)
        let forwarding = Task {
            guard let source else { return }
            for await value in source { continuation.yield(value) }
        }
        continuation.onTermination = { [weak self] _ in
            forwarding.cancel()
            self?.observed.withLock { $0[token] = nil }
        }
        return stream
    }

    func workspaces() -> AsyncStream<[Workspace]> { base.workspaces() }
    func perform(_ command: Command) async throws -> CommandID { try await base.perform(command) }
    func undo(_ commandID: CommandID) async throws -> CommandID { try await base.undo(commandID) }
    func retryFailed() async { await base.retryFailed() }
    func upcoming() -> AsyncStream<[UpcomingDay]> { base.upcoming() }
    func openTaskCounts() -> AsyncStream<OpenTaskCounts> { base.openTaskCounts() }
    func inbox() -> AsyncStream<[TaskItem]> { base.inbox() }
    func planned() -> AsyncStream<[TaskItem]> { base.planned() }
    func projects() -> AsyncStream<[Project]> { base.projects() }
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    func labels() -> AsyncStream<[TaskLabel]> { base.labels() }
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> { base.labelTasks(id) }
    func places() -> AsyncStream<[Place]> { base.places() }
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws { await base.setKeepsOpenSubtasks(keeps) }
    func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        base.completed(scope, limit: limit)
    }
    func search(_ text: String) -> AsyncStream<[TaskItem]> { base.search(text) }
    func status() -> AsyncStream<RepositoryStatus> { base.status() }
    func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        await base.commandSyncStateSnapshot(id)
    }
}
