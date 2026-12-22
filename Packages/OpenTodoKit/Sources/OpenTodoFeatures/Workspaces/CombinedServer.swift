import Foundation
import OpenTodoModel
import OpenTodoRepository

/// The same partition for a live subscription and a local read of an inactive server.
/// A server without a workspace directory has one source with a nil workspace ID.
struct WorkspaceGroup: Equatable, Sendable {
    let workspace: Workspace?
    let tasks: [TaskItem]
    let headings: [TaskID: ServerListHeading]

    /// Keep a heading only on the first visible row of each group. The first
    /// task of the original day can have been filtered into another workspace.
    init(workspace: Workspace?, tasks: [TaskItem], sections: [TaskID: ServerListHeading] = [:]) {
        self.workspace = workspace
        self.tasks = tasks
        var starts: [TaskID: ServerListHeading] = [:]
        if !sections.isEmpty {
            var previous: ServerListHeading?
            for task in tasks {
                guard let section = sections[task.id], previous != section else { continue }
                starts[task.id] = section
                previous = section
            }
        }
        headings = starts
    }

    static func split(
        _ tasks: [TaskItem], scope: WorkspaceScope, parents: [TaskID: TaskItem],
        sections: [TaskID: ServerListHeading] = [:]
    ) -> [Self] {
        guard scope.isPartitioned else {
            return [Self(workspace: scope.workspaces.first, tasks: tasks, sections: sections)]
        }
        let listed = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = Dictionary(grouping: tasks) { task in
            scope.partition.workspace(ofTask: task) { listed[$0] ?? parents[$0] }
        }
        return scope.workspaces.map { Self(workspace: $0, tasks: rows[$0.id] ?? [], sections: sections) }
    }
}

/// One server's contribution to a combined view. A failed read cannot establish
/// whether a missing workspace has been revoked.
public struct CombinedServer: Sendable {
    public struct Source: Identifiable, Sendable {
        public let id: WorkspaceRef
        public let workspace: Workspace?
        public let tasks: [TaskItem]
        public let headings: [TaskID: ServerListHeading]
    }

    public let sources: [Source]
    public private(set) var lastSyncedAt: Date?
    public let isLive: Bool
    public var isUnavailable: Bool { sources.isEmpty }

    init(owner: RouteOwner, groups: [WorkspaceGroup] = [], synced: Date? = nil, live: Bool = false) {
        lastSyncedAt = synced
        isLive = live
        let directories = groups.compactMap(\.workspace)
        guard Set(directories.map(\.id)).count == directories.count,
            directories.allSatisfy({ $0.id.isWellFormed && !EncryptedValue.isEncrypted($0.name) }),
            groups.allSatisfy({ !$0.tasks.contains { $0.isTitleEncrypted || $0.areNotesEncrypted } })
        else {
            sources = []
            return
        }
        sources = groups.map {
            Source(
                id: WorkspaceRef($0.workspace?.id, owner: owner), workspace: $0.workspace,
                tasks: $0.tasks, headings: $0.headings)
        }
    }

    /// Grouping and checking the text run off the UI actor. A pending count or
    /// connectivity change alone does not affect what this view displays.
    static func updates(
        _ list: CombinedTaskList, repository: any Repository, owner: RouteOwner, live: Bool
    ) -> AsyncStream<(CombinedServer, Date?)> {
        let groups = CombinedTaskList.groups(list, repository: repository)
        let (servers, sink) = AsyncStream.makeStream(of: CombinedServer.self, bufferingPolicy: .bufferingNewest(1))
        let validation = Task {
            for await rows in groups {
                guard !Task.isCancelled else { break }
                sink.yield(CombinedServer(owner: owner, groups: rows, live: live))
            }
            sink.finish()
        }
        sink.onTermination = { _ in validation.cancel() }
        return StreamCombiner.combine(servers, repository.status().mapDistinct { $0.lastSyncedAt })
    }

    func synced(at date: Date?) -> Self {
        var copy = self
        copy.lastSyncedAt = date
        return copy
    }

    static func cached(
        _ list: CombinedTaskList, at url: URL, owner: RouteOwner, user: String
    ) async throws -> (server: CombinedServer, next: Date) {
        let cached = try await LiveRepository.cachedList(
            at: url, user: user, query: list.cachedQuery, now: Date(), calendar: .current)
        try Task.checkCancellation()
        let rows = WorkspaceGroup.split(
            cached.rows.tasks, scope: cached.scope, parents: cached.parents, sections: cached.rows.sections)
        return (CombinedServer(owner: owner, groups: rows, synced: cached.synced), cached.next)
    }

    /// Reuse the same selection rules everywhere, including a missing saved view.
    public func selected(in views: WorkspaceViews) -> [Source] {
        let chosen = Set(views.resolve(available: sources.map(\.id), current: []))
        return sources.filter { chosen.contains($0.id) }
    }

    /// Keep a missing source in a named view, even when it was the last source.
    public func missing(in view: WorkspaceViews.Saved?) -> [WorkspaceRef] {
        guard let view, let owner = sources.first?.id.owner else { return [] }
        return view.sources.subtracting(sources.map(\.id)).filter { $0.owner == owner }
            .sorted { ($0.value?.rawValue ?? "") < ($1.value?.rawValue ?? "") }
    }
}

extension CombinedTaskList {
    var cachedQuery: LiveRepository.CachedQuery {
        switch self {
        case .today: .today
        case .inbox: .inbox
        case .upcoming: .upcoming
        case .assigned: .assigned
        case let .search(text): .search(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }
}
