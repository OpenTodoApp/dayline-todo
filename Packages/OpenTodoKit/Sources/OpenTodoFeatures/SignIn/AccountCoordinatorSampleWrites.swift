// Labs only (docs/labs-access.md): no Release build contains this file's code.
#if DEBUG
import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Why a sample write was refused. Nothing was written when one of these is thrown.
public enum SampleWriteError: Error, Equatable, Sendable {
    /// The coordinator is not the sample coordinator (``AccountCoordinator/samples()``).
    case notSample
    /// The coordinator was closed.
    case closed
    /// The coordinator is refreshing or removing an account.
    case busy
    /// The test screen is not in the foreground.
    case inactive
    /// No attached server has this owner (removed, or never attached).
    case missingServer
    /// The account must sign in again.
    case needsLogin
    /// The server's repository is not the in-memory sample repository.
    case notSampleRepository
    /// The workspace or project is not (or no longer) the one named. Never answered by
    /// writing somewhere broader.
    case missingDestination
    /// The task does not exist in the named workspace of this owner.
    case missingTask
    /// The task is already completed.
    case alreadyCompleted
    /// Repeating tasks are completed through the server; samples refuse them.
    case repeating
    /// The completion was not made by this coordinator for this server, was already
    /// undone, or its server was removed since.
    case staleAction
    /// The title is empty after trimming.
    case emptyTitle
}

/// Sample completions this process made, so an undo only ever reaches the exact server
/// instance that made it, once. Weak references: a removed or closed server makes its
/// entries stale instead of matching a later object at the same address.
@MainActor
private enum SampleCompletionLedger {
    struct Entry {
        weak var coordinator: AccountCoordinator?
        weak var server: AccountCoordinator.Server?
        let owner: RouteOwner
        let task: TaskID
    }

    static var entries: [CommandID: Entry] = [:]

    static func record(_ id: CommandID, entry: Entry) {
        entries = entries.filter { $0.value.server != nil && $0.value.coordinator != nil }
        entries[id] = entry
    }
}

extension AccountCoordinator {
    /// Adds a task to the sample data of `destination.owner`: into `project`, or into the
    /// Inbox of `destination.value` (`nil`: the default workspace). The project must
    /// belong to the same owner and lie in exactly that workspace.
    public func addSampleTask(title: String, to destination: Routed<WorkspaceID?>, project: ProjectRef?) async throws {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SampleWriteError.emptyTitle }
        if let project, project.owner != destination.owner { throw SampleWriteError.missingDestination }
        let (server, repository) = try sampleTarget(destination.owner)
        let projects = try await repository.currentProjects()
        // Everything may have changed while reading.
        let current = try sampleTarget(destination.owner)
        guard current.server === server else { throw SampleWriteError.missingServer }
        let workspace = try sampleWorkspace(destination.value, on: server, projects: projects)
        var task = TaskItem(id: .generate(), title: trimmed, createdAt: Date())
        if let project {
            guard let found = projects.first(where: { $0.id == project.value }), !found.isArchived,
                server.projects.contains(where: { $0.id == project.value }),
                workspace.partition.workspace(ofProject: found.id) == workspace.id
            else { throw SampleWriteError.missingDestination }
            task.projectID = found.id
        } else {
            // The default workspace's Inbox carries no workspace ID.
            task.workspaceID = workspace.id == workspace.partition.defaultID ? nil : workspace.id
        }
        try await repository.perform(.create(id: .generate(), task: task))
    }

    /// Completes `ref` in the sample data of its owner, when it is an open task of exactly
    /// `workspace` (`nil`: the default workspace).
    /// - Returns: the completion, for ``undoSampleCompletion(_:)``.
    public func completeSampleTask(_ ref: TaskRef, in workspace: WorkspaceID?) async throws -> Routed<CommandID> {
        let (server, repository) = try sampleTarget(ref.owner)
        guard let task = try await repository.currentTask(ref.value), !task.isDeleted else {
            throw SampleWriteError.missingTask
        }
        let projects = try await repository.currentProjects()
        var parents: [TaskID: TaskItem] = [:]
        var next = task.parentID
        while let id = next, parents[id] == nil, parents.count < 64 {
            guard let parent = try await repository.currentTask(id) else { break }
            parents[id] = parent
            next = parent.parentID
        }
        let current = try sampleTarget(ref.owner)
        guard current.server === server else { throw SampleWriteError.missingServer }
        let target = try sampleWorkspace(workspace, on: server, projects: projects)
        guard target.partition.workspace(ofTask: task, parent: { parents[$0] }) == target.id else {
            throw SampleWriteError.missingTask
        }
        guard !task.isCompleted else { throw SampleWriteError.alreadyCompleted }
        guard !task.isRecurring else { throw SampleWriteError.repeating }
        let id = try await repository.perform(.complete(id: .generate(), taskID: task.id, completedAt: Date()))
        SampleCompletionLedger.record(
            id, entry: .init(coordinator: self, server: server, owner: ref.owner, task: task.id))
        return Routed(id, owner: ref.owner)
    }

    /// Undoes a completion returned by ``completeSampleTask(_:in:)`` on the same server
    /// instance, once.
    public func undoSampleCompletion(_ ref: Routed<CommandID>) async throws {
        guard let entry = SampleCompletionLedger.entries[ref.value], entry.owner == ref.owner,
            entry.coordinator === self, let recorded = entry.server
        else { throw SampleWriteError.staleAction }
        let (server, repository) = try sampleTarget(ref.owner)
        guard server === recorded else { throw SampleWriteError.staleAction }
        // Claimed before the write, so a second undo racing this one is refused.
        SampleCompletionLedger.entries[ref.value] = nil
        do {
            try await repository.undo(ref.value)
        } catch {
            SampleCompletionLedger.entries[ref.value] = entry
            throw error
        }
    }

    // MARK: Guards

    /// The attached sample server of `owner` and its in-memory repository, after every
    /// coordinator-wide check. Called again after each suspension.
    private func sampleTarget(_ owner: RouteOwner) throws -> (Server, FixtureRepository) {
        guard isSample else { throw SampleWriteError.notSample }
        guard !isClosed else { throw SampleWriteError.closed }
        guard !busy else { throw SampleWriteError.busy }
        guard active else { throw SampleWriteError.inactive }
        guard case .account = owner, let server = servers.first(where: { $0.id == owner }) else {
            throw SampleWriteError.missingServer
        }
        guard !server.needsLogin else { throw SampleWriteError.needsLogin }
        // Never a live repository, whatever else is true.
        guard let repository = server.repository.base as? FixtureRepository else {
            throw SampleWriteError.notSampleRepository
        }
        return (server, repository)
    }

    /// The exact workspace named: a known workspace, or the default for `nil`. An unknown
    /// ID is refused, never read as the default.
    private func sampleWorkspace(
        _ id: WorkspaceID?, on server: Server, projects: [Project]
    ) throws -> (id: WorkspaceID?, partition: WorkspacePartition) {
        let partition = WorkspacePartition(workspaces: server.workspaces, projects: projects)
        if let id {
            guard server.workspaces.contains(where: { $0.id == id }) else { throw SampleWriteError.missingDestination }
            return (id, partition)
        }
        // `nil` names the default workspace, so one must be known.
        guard let fallback = partition.defaultID else { throw SampleWriteError.missingDestination }
        return (fallback, partition)
    }
}
#endif
