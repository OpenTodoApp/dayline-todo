import Foundation
import OpenTodoModel
import OpenTodoRepository

/// The open account's lists that the Watch shows next to Today (issue #97,
/// docs/watch-lists.md): the Inbox, Upcoming and the first favorite projects of the workspace
/// chosen on this device. `PhoneWatchLink` in the app hands them to the Watch bridge.
///
/// - Everything of one value is of one workspace: a single consumer applies one
///   ``WorkspaceScope`` to all lists, so a switch never mixes two.
/// - Tasks assigned to someone else are left out where the lists leave them out
///   (``OthersTasksFilter``), as from the Watch's Today.
/// - A favorite whose project is archived, gone, encrypted or in another workspace is skipped,
///   and the next one takes its place (``ServerFavorites/canOpen(_:in:scope:)``).
public enum WatchListsFeed {
    /// The most favorite projects.
    public static let maximumProjectCount = 3

    public struct ProjectTasks: Hashable, Sendable {
        public var project: Project
        public var tasks: [TaskItem]
    }

    public struct Content: Hashable, Sendable {
        /// `nil` for an account with one workspace or none.
        public var workspace: Workspace?
        public var inbox: [TaskItem]
        public var upcoming: [UpcomingDay]
        public var projects: [ProjectTasks]
    }

    private enum Event: Sendable {
        case inbox([TaskItem])
        case upcoming([UpcomingDay])
        case projects([Project])
        case workspaces([Workspace])
        case filter(OthersTasksFilter)
        case workspace(WorkspaceID?)
        case favorites([ProjectID])
        case rows(ProjectID, [TaskItem])
    }

    /// The lists once all of them are known, and again after every change, without repeats.
    ///
    /// - Parameters:
    ///   - repository: the account's own repository, not one scoped to a workspace.
    ///   - workspace: the workspace chosen on this device; ends never, or the last value stays.
    ///   - favorites: the account's favorite projects of every workspace, in their order.
    public static func updates(
        of repository: any Repository, workspace: AsyncStream<WorkspaceID?>, favorites: AsyncStream<[ProjectID]>
    ) -> AsyncStream<Content> {
        let (stream, continuation) = AsyncStream.makeStream(of: Content.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            let (events, send) = AsyncStream.makeStream(of: Event.self)
            await withTaskGroup(of: Void.self) { group in
                forward(repository.inboxRows(), to: send, in: &group) { .inbox($0) }
                forward(repository.upcomingRows(), to: send, in: &group) { .upcoming($0) }
                forward(repository.projects(), to: send, in: &group) { .projects($0) }
                forward(repository.workspaces(), to: send, in: &group) { .workspaces($0) }
                forward(OthersTasksFilter.updates(of: repository), to: send, in: &group) { .filter($0) }
                forward(workspace, to: send, in: &group) { .workspace($0) }
                forward(favorites, to: send, in: &group) { .favorites($0) }
                group.addTask {
                    await follow(events, of: repository, send: send, yield: continuation)
                }
                await group.waitForAll()
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private static func forward<Value: Sendable>(
        _ values: AsyncStream<Value>, to send: AsyncStream<Event>.Continuation, in group: inout TaskGroup<Void>,
        as event: @escaping @Sendable (Value) -> Event
    ) {
        group.addTask {
            for await value in values { send.yield(event(value)) }
        }
    }

    /// The one consumer of all events, until cancelled.
    private static func follow(
        _ events: AsyncStream<Event>, of repository: any Repository, send: AsyncStream<Event>.Continuation,
        yield continuation: AsyncStream<Content>.Continuation
    ) async {
        let resolver = ParentResolver(base: repository)
        var state = State()
        var followed: [ProjectID: Task<Void, Never>] = [:]
        var last: Content?
        for await event in events {
            state.take(event)
            guard let scope = state.scope else { continue }
            let shown = await projects(of: state.favorites ?? [], in: scope)
            for id in followed.keys where !shown.contains(where: { $0.id == id }) {
                followed.removeValue(forKey: id)?.cancel()
                state.rows[id] = nil
            }
            for project in shown where followed[project.id] == nil {
                let (id, rows) = (project.id, repository.projectRows(project.id))
                followed[id] = Task {
                    for await tasks in rows where !Task.isCancelled { send.yield(.rows(id, tasks)) }
                }
            }
            guard let content = await state.content(showing: shown, in: scope, resolver: resolver), content != last
            else { continue }
            last = content
            continuation.yield(content)
        }
        for task in followed.values { task.cancel() }
    }

    private static func projects(of favorites: [ProjectID], in scope: WorkspaceScope) async -> [Project] {
        let workspace = scope.current ?? scope.workspaces.first(where: \.isDefault)?.id
        let byID = Dictionary(scope.allProjects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<ProjectID>()
        var shown: [Project] = []
        for id in favorites where shown.count < maximumProjectCount && seen.insert(id).inserted {
            guard let project = byID[id], await ServerFavorites.canOpen(id, in: workspace, scope: scope) else {
                continue
            }
            shown.append(project)
        }
        return shown
    }

    private struct State {
        var inbox: [TaskItem]?
        var upcoming: [UpcomingDay]?
        var projects: [Project]?
        var workspaces: [Workspace]?
        var filter: OthersTasksFilter?
        /// The outer `nil`: not known yet; the inner one: nothing chosen.
        var chosen: WorkspaceID??
        var favorites: [ProjectID]?
        var rows: [ProjectID: [TaskItem]] = [:]
        private(set) var scope: WorkspaceScope?

        mutating func take(_ event: Event) {
            switch event {
            case let .inbox(tasks): inbox = tasks
            case let .upcoming(days): upcoming = days
            case let .projects(list): projects = list
            case let .workspaces(list): workspaces = list
            case let .filter(value): filter = value
            case let .workspace(id): chosen = .some(id)
            case let .favorites(ids): favorites = ids
            case let .rows(id, tasks): rows[id] = tasks
            }
            switch event {
            case .projects, .workspaces, .workspace:
                guard let projects, let workspaces, let chosen else { return }
                scope = WorkspaceScope(workspaces: workspaces, projects: projects, chosen: chosen)
            default: break
            }
        }

        /// `nil` until every list is known.
        func content(showing shown: [Project], in scope: WorkspaceScope, resolver: ParentResolver) async -> Content? {
            guard let inbox, let upcoming, let filter, favorites != nil, shown.allSatisfy({ rows[$0.id] != nil })
            else { return nil }
            let all = inbox + upcoming.flatMap(\.tasks)
            let parents = await resolver.parents(of: all, in: scope)
            return Content(
                workspace: scope.currentWorkspace,
                inbox: filter.visible(scope.tasks(inbox, parents: parents)),
                upcoming: scope.upcoming(upcoming, parents: parents).compactMap { day in
                    let tasks = filter.visible(day.tasks)
                    return tasks.isEmpty ? nil : UpcomingDay(day: day.day, tasks: tasks)
                },
                projects: shown.map { ProjectTasks(project: $0, tasks: filter.visible(rows[$0.id] ?? [])) })
        }
    }
}
