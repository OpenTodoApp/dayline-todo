import Foundation
import OpenTodoModel
import OpenTodoRepository

/// One of the lists a combined, multi-server view shows per source workspace (issue #58).
public enum CombinedTaskList: Hashable, Sendable {
    case today
    case inbox
    case upcoming
    case assigned
    /// Search for this text; an empty or blank text lists nothing.
    case search(String)
}

extension CombinedTaskList {
    /// The rows of `list` in one source workspace of one server, live, until the iterating
    /// task is cancelled.
    ///
    /// Scoped by `workspace` alone, never by the account's choice on this device
    /// (``WorkspaceSelection``), so a combined view can show several workspaces of one
    /// account side by side. Pass the account's own, unscoped repository
    /// (``Repository/unscoped``); a ``WorkspaceScopedRepository`` would filter twice.
    ///
    /// - `workspace == nil` means "the whole account" and is honoured only while the server
    ///   lists no workspaces at all; once it lists any, nothing is listed.
    /// - A `workspace` the server no longer lists (left, removed, revoked) lists nothing:
    ///   it never falls back to the default workspace or to everything. When it comes back,
    ///   its rows do too.
    /// - A `workspace` that is the server's only one lists everything, as upstream ("an
    ///   account with one workspace sees everything").
    /// - Nothing is yielded before the server's workspaces and projects are known.
    /// - A task that follows a parent outside the list also follows that parent's later
    ///   moves. It is left out while the parent has not been read or cannot be, and never
    ///   holds up the other rows or a revocation.
    /// - Consecutive equal rows are yielded once.
    ///
    /// The rows, in the repository's order: Today is Overdue, then today, then the evening
    /// (``TodayBuckets/all``); Upcoming is its days in order with each task once, at its
    /// first day (a repeating task appears at its next occurrence); Inbox, Assigned to me
    /// and Search are the repository's lists. Tasks keep the repository's semantics
    /// (dates, recurrence, assignment, subtasks of the row variants).
    public static func rows(
        _ list: CombinedTaskList, repository: any Repository, workspace: WorkspaceID?
    ) -> AsyncStream<[TaskItem]> {
        if case let .search(text) = list, text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return AsyncStream { $0.yield([]) }
        }
        return groups(list, repository: repository).mapDistinct { groups in
            groups.first { $0.workspace?.id == workspace }?.tasks ?? []
        }
    }

    /// One subscription per account, even when a view contains many of its workspaces.
    static func groups(_ list: CombinedTaskList, repository: any Repository) -> AsyncStream<[WorkspaceGroup]> {
        let source: AsyncStream<[TaskItem]>
        switch list {
        case .today:
            return grouped(repository.todayRows(), repository: repository) { ServerListRows(today: $0) }
        case .inbox:
            source = repository.inboxRows()
        case .upcoming:
            return grouped(repository.upcomingRows(), repository: repository) { ServerListRows(upcoming: $0) }
        case .assigned:
            // CombinedServer checks for encrypted notes. The ordinary assigned row query
            // deliberately omits those notes and cannot provide that evidence.
            source = repository.assignedToMe()
        case let .search(text):
            let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wanted.isEmpty else { return AsyncStream { $0.yield([]) } }
            source = repository.searchRows(wanted)
        }
        return grouped(source, repository: repository) { ServerListRows($0) }
    }

    /// One device calendar per view. Repeated occurrences of the same event on the
    /// same day share an ID. A multi-day event still has one row on each day.
    public func calendarRows(
        _ occurrences: [CalendarEventOccurrence], today: CalendarDay
    ) -> [CalendarEventOccurrence] {
        let days: ClosedRange<CalendarDay>
        switch self {
        case .today: days = today...today
        case .upcoming: days = today.adding(days: 1)...today.adding(days: 7)
        case .inbox, .assigned, .search: return []
        }
        var seen = Set<String>()
        return occurrences.filter { days.contains($0.day) && seen.insert($0.id).inserted }
    }

    /// One consumer handles the rows, the workspaces, the projects and the parents in turn,
    /// so nothing computed for an older workspace list is yielded after a newer one.
    private static func grouped<Input: Sendable>(
        _ source: AsyncStream<Input>, repository: any Repository,
        rows: @escaping @Sendable (Input) -> ServerListRows
    ) -> AsyncStream<[WorkspaceGroup]> {
        let structure = StreamCombiner.combine(repository.workspaces(), repository.projects())
        let inputs = StreamCombiner.combine(source, structure)
        let (events, sink) = AsyncStream.makeStream(of: ScopeEvent.self)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [WorkspaceGroup].self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            for await (tasks, (workspaces, projects)) in inputs {
                let scope = WorkspaceScope(workspaces: workspaces, projects: projects, chosen: nil)
                sink.yield(.input(rows(tasks), scope))
            }
            sink.finish()
        }
        let task = Task {
            var parents = ObservedParents(repository: repository, sink: sink)
            var tasks = ServerListRows([])
            var scope: WorkspaceScope?
            var last: [WorkspaceGroup]?
            for await event in events {
                switch event {
                case let .input(newTasks, newScope): (tasks, scope) = (newTasks, newScope)
                case let .parents(read, observation):
                    guard parents.receive(read, from: observation) else { continue }
                }
                guard let scope else { continue }
                let rows = parents.groups(of: tasks, in: scope)
                guard !Task.isCancelled else { break }
                guard rows != last else { continue }
                last = rows
                continuation.yield(rows)
            }
            parents.stop()
            continuation.finish()
        }
        continuation.onTermination = { _ in
            forwarding.cancel()
            task.cancel()
        }
        return stream
    }
}

/// Tasks by ID, `nil` when there is no such task. A task without an entry has not been read,
/// or cannot be.
private typealias ReadTasks = [TaskID: TaskItem?]

/// What can change the rows of one source workspace.
private enum ScopeEvent: Sendable {
    /// One account’s rows and workspace directory.
    case input(ServerListRows, WorkspaceScope)
    /// Parents as the numbered observation read them.
    case parents(ReadTasks, Int)
}

/// The parent tasks a list needs for its workspace and does not hold, observed for as long
/// as it needs them: the list itself does not change when such a parent moves.
///
/// The live repository on SQLite reads all of them and their ancestors in one observation, so
/// a commit costs one read and one grouping however many there are. Any other repository
/// observes each on its own, and an ancestor once the walk reaches it.
private struct ObservedParents {
    private struct Observation {
        let ids: Set<TaskID>
        let task: Task<Void, Never>
        var read: ReadTasks = [:]
    }

    private let repository: any Repository
    private let sink: AsyncStream<ScopeEvent>.Continuation
    /// Observes tasks and their ancestors together; `nil` when the repository cannot.
    private let together: (@Sendable (Set<TaskID>) -> AsyncStream<ReadTasks>)?
    private var observations: [Int: Observation] = [:]
    /// The number of the observation started last.
    private var newest = 0

    init(repository: any Repository, sink: AsyncStream<ScopeEvent>.Continuation) {
        self.repository = repository
        self.sink = sink
        together = (repository.unscoped as? LiveRepository)?.ancestorObservation
    }

    /// Keeps what an observation read; `false` when that observation has ended.
    mutating func receive(_ read: ReadTasks, from number: Int) -> Bool {
        guard observations[number] != nil else { return false }
        observations[number]?.read = read
        if together != nil {
            for earlier in observations.keys where earlier < number { end(earlier) }
        }
        return true
    }

    /// The rows of `tasks` in `scope`, without those whose parents have not been read.
    /// Observes exactly the parents these rows need.
    mutating func groups(of rows: ServerListRows, in scope: WorkspaceScope) -> [WorkspaceGroup] {
        let tasks = rows.tasks
        guard scope.isPartitioned else {
            stop()
            return [.init(workspace: scope.workspaces.first, tasks: tasks, sections: rows.sections)]
        }
        let listed = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let read = observations.values.reduce(into: ReadTasks()) { all, observation in
            all.merge(observation.read) { _, new in new }
        }
        var needed: Set<TaskID> = []
        let resolved = tasks.filter {
            Self.isResolved($0, listed: listed, read: read, partition: scope.partition, needed: &needed)
        }
        if let together {
            observe(scope.missingParents(of: tasks), with: together)
        } else {
            observeEach(needed)
        }
        return WorkspaceGroup.split(
            resolved, scope: scope, parents: read.compactMapValues { $0 }, sections: rows.sections)
    }

    mutating func stop() {
        for observation in observations.values { observation.task.cancel() }
        observations = [:]
    }

    /// Walks up from `task` as ``WorkspacePartition/workspace(ofTask:parent:)`` does, adding
    /// each parent that is not listed to `needed`. `false` when one has not been read.
    private static func isResolved(
        _ task: TaskItem, listed: [TaskID: TaskItem], read: ReadTasks, partition: WorkspacePartition,
        needed: inout Set<TaskID>
    ) -> Bool {
        var current = task
        for _ in 0..<64 {
            if let projectID = current.projectID, partition.knows(projectID) { return true }
            guard let parentID = current.parentID else { return true }
            if let parent = listed[parentID] {
                current = parent
                continue
            }
            needed.insert(parentID)
            guard let value = read[parentID] else { return false }
            guard let parent = value else { return true }
            current = parent
        }
        return true
    }

    /// One observation for all `ids`. The one before it goes on until this one has read, so
    /// that a new parent does not take the other parents' rows off the list.
    private mutating func observe(
        _ ids: Set<TaskID>, with together: @Sendable (Set<TaskID>) -> AsyncStream<ReadTasks>
    ) {
        guard !ids.isEmpty else { return stop() }
        guard observations[newest]?.ids != ids else { return }
        start(ids, together(ids))
    }

    /// One observation for each of `ids`.
    private mutating func observeEach(_ ids: Set<TaskID>) {
        for (number, observation) in observations where !observation.ids.isSubset(of: ids) { end(number) }
        let observed = observations.values.reduce(into: Set<TaskID>()) { $0.formUnion($1.ids) }
        for id in ids.subtracting(observed) {
            start([id], repository.task(id).mapDistinct { [id: $0] })
        }
    }

    private mutating func start(_ ids: Set<TaskID>, _ values: AsyncStream<ReadTasks>) {
        newest += 1
        let (number, sink) = (newest, self.sink)
        let task = Task {
            for await read in values { sink.yield(.parents(read, number)) }
        }
        observations[number] = Observation(ids: ids, task: task)
    }

    private mutating func end(_ number: Int) {
        observations.removeValue(forKey: number)?.task.cancel()
    }
}

extension AsyncStream where Element: Sendable {
    /// Every value through `transform`, until the iterating task is cancelled.
    func mapDistinct<Value: Sendable & Equatable>(
        _ transform: @escaping @Sendable (Element) -> Value
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream<Value>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var last: Value?
            for await value in self {
                let rows = transform(value)
                if rows != last { continuation.yield(rows) }
                last = .some(rows)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
