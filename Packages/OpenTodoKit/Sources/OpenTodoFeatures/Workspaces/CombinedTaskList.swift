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
    ///
    /// The rows, in the repository's order: Today is Overdue, then today, then the evening
    /// (``TodayBuckets/all``); Upcoming is its days in order with each task once, at its
    /// first day (a repeating task appears at its next occurrence); Inbox, Assigned to me
    /// and Search are the repository's lists. Tasks keep the repository's semantics
    /// (dates, recurrence, assignment, subtasks of the row variants).
    public static func rows(
        _ list: CombinedTaskList, repository: any Repository, workspace: WorkspaceID?
    ) -> AsyncStream<[TaskItem]> {
        let source: AsyncStream<[TaskItem]>
        switch list {
        case .today:
            source = repository.todayRows().mapRows { $0.all }
        case .inbox:
            source = repository.inboxRows()
        case .upcoming:
            source = repository.upcomingRows().mapRows { firstOccurrences($0) }
        case .assigned:
            source = repository.assignedToMe()
        case let .search(text):
            let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wanted.isEmpty else {
                // Nothing to look for: an empty list, kept open like every other list.
                let (stream, continuation) = AsyncStream.makeStream(
                    of: [TaskItem].self, bufferingPolicy: .bufferingNewest(1))
                continuation.yield([])
                return stream
            }
            source = repository.searchRows(wanted)
        }
        return scoped(source, repository: repository, workspace: workspace)
    }

    /// Each task once, at its first day.
    static func firstOccurrences(_ days: [UpcomingDay]) -> [TaskItem] {
        var seen: Set<TaskID> = []
        return days.flatMap(\.tasks).filter { seen.insert($0.id).inserted }
    }

    /// The scope `rows` filters by: `nil` when nothing may be listed.
    static func scope(
        for workspace: WorkspaceID?, workspaces: [Workspace], projects: [Project]
    ) -> WorkspaceScope? {
        guard let workspace else { return workspaces.isEmpty ? .everything : nil }
        guard workspaces.contains(where: { $0.id == workspace }) else { return nil }
        let scope = WorkspaceScope(workspaces: workspaces, projects: projects, chosen: workspace)
        // Two or more: resolved to the one asked for (it exists). One: everything.
        guard scope.current == nil || scope.current == workspace else { return nil }
        return scope
    }

    private static func scoped(
        _ source: AsyncStream<[TaskItem]>, repository: any Repository, workspace: WorkspaceID?
    ) -> AsyncStream<[TaskItem]> {
        let resolver = ParentResolver(base: repository)
        let structure = StreamCombiner.combine(repository.workspaces(), repository.projects())
        let (stream, continuation) = AsyncStream.makeStream(
            of: [TaskItem].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await (tasks, (workspaces, projects)) in StreamCombiner.combine(source, structure) {
                guard let scope = scope(for: workspace, workspaces: workspaces, projects: projects) else {
                    continuation.yield([])
                    continue
                }
                let parents = await resolver.parents(of: tasks, in: scope)
                guard !Task.isCancelled else { break }
                continuation.yield(scope.tasks(tasks, parents: parents))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

extension AsyncStream where Element: Sendable {
    /// Every value through `transform`, until the iterating task is cancelled.
    fileprivate func mapRows(
        _ transform: @escaping @Sendable (Element) -> [TaskItem]
    ) -> AsyncStream<[TaskItem]> {
        let (stream, continuation) = AsyncStream<[TaskItem]>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await value in self { continuation.yield(transform(value)) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}
