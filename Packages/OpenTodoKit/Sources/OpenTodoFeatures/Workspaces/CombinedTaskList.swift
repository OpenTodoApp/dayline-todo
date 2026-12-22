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
    ///   moves. It is left out until the parent has been read, and never holds up the other
    ///   rows or a revocation.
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
            source = repository.todayRows().mapDistinct { $0.all }
        case .inbox:
            source = repository.inboxRows()
        case .upcoming:
            source = repository.upcomingRows().mapDistinct { firstOccurrences($0) }
        case .assigned:
            source = repository.assignedToMe()
        case let .search(text):
            let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wanted.isEmpty else { return AsyncStream { $0.yield([]) } }
            source = repository.searchRows(wanted)
        }
        return grouped(source, repository: repository)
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

    /// Each task once, at its first day.
    static func firstOccurrences(_ days: [UpcomingDay]) -> [TaskItem] {
        var seen: Set<TaskID> = []
        return days.flatMap(\.tasks).filter { seen.insert($0.id).inserted }
    }

    /// One consumer handles the rows, the workspaces, the projects and the parents in turn,
    /// so nothing computed for an older workspace list is yielded after a newer one.
    private static func grouped(
        _ source: AsyncStream<[TaskItem]>, repository: any Repository
    ) -> AsyncStream<[WorkspaceGroup]> {
        let structure = StreamCombiner.combine(repository.workspaces(), repository.projects())
        let inputs = StreamCombiner.combine(source, structure)
        let (events, sink) = AsyncStream.makeStream(of: ScopeEvent.self)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [WorkspaceGroup].self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            for await (tasks, (workspaces, projects)) in inputs {
                sink.yield(.input(tasks, WorkspaceScope(workspaces: workspaces, projects: projects, chosen: nil)))
            }
            sink.finish()
        }
        let task = Task {
            var parents = ObservedParents(repository: repository, sink: sink)
            var tasks: [TaskItem] = []
            var scope: WorkspaceScope?
            var last: [WorkspaceGroup]?
            for await event in events {
                switch event {
                case let .input(newTasks, newScope): (tasks, scope) = (newTasks, newScope)
                case let .parent(id, observation, value):
                    guard parents.receive(value, for: id, from: observation) else { continue }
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

/// What can change the rows of one source workspace.
private enum ScopeEvent: Sendable {
    /// One account’s rows and workspace directory.
    case input([TaskItem], WorkspaceScope)
    /// A parent as the numbered observation read it; `nil` when there is no such task.
    case parent(TaskID, Int, TaskItem?)
}

/// The parent tasks a list needs for its workspace and does not hold, observed for as long
/// as it needs them: the list itself does not change when such a parent moves.
private struct ObservedParents {
    private struct Entry {
        let observation: Int
        let task: Task<Void, Never>
        var isRead = false
        /// `nil` until read, and when there is no such task.
        var value: TaskItem?
    }

    let repository: any Repository
    let sink: AsyncStream<ScopeEvent>.Continuation
    private var entries: [TaskID: Entry] = [:]
    private var observations = 0

    init(repository: any Repository, sink: AsyncStream<ScopeEvent>.Continuation) {
        self.repository = repository
        self.sink = sink
    }

    /// Keeps `value`; `false` when it comes from an observation that has ended.
    mutating func receive(_ value: TaskItem?, for id: TaskID, from observation: Int) -> Bool {
        guard entries[id]?.observation == observation else { return false }
        entries[id]?.isRead = true
        entries[id]?.value = value
        return true
    }

    /// The rows of `tasks` in `scope`, without those whose parents are still being read.
    /// Observes exactly the parents these rows need.
    mutating func groups(of tasks: [TaskItem], in scope: WorkspaceScope) -> [WorkspaceGroup] {
        guard scope.isPartitioned else {
            stop()
            return [.init(workspace: scope.workspaces.first, tasks: tasks)]
        }
        let listed = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var needed: Set<TaskID> = []
        let resolved = tasks.filter { isResolved($0, listed: listed, partition: scope.partition, needed: &needed) }
        observe(needed)
        return WorkspaceGroup.split(resolved, scope: scope, parents: entries.compactMapValues(\.value))
    }

    mutating func stop() { observe([]) }

    /// Walks up from `task` as ``WorkspacePartition/workspace(ofTask:parent:)`` does, adding
    /// each parent that is not listed to `needed`. `false` when one has not been read yet.
    private func isResolved(
        _ task: TaskItem, listed: [TaskID: TaskItem], partition: WorkspacePartition, needed: inout Set<TaskID>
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
            guard let entry = entries[parentID], entry.isRead else { return false }
            guard let parent = entry.value else { return true }
            current = parent
        }
        return true
    }

    private mutating func observe(_ needed: Set<TaskID>) {
        for (id, entry) in entries where !needed.contains(id) {
            entry.task.cancel()
            entries[id] = nil
        }
        for id in needed where entries[id] == nil {
            observations += 1
            let observation = observations
            let (repository, sink) = (self.repository, self.sink)
            let task = Task {
                for await value in repository.task(id) {
                    sink.yield(.parent(id, observation, value))
                }
            }
            entries[id] = Entry(observation: observation, task: task)
        }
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
