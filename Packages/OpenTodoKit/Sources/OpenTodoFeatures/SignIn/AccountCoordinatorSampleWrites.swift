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
    /// The completion or rename was not made by this coordinator for this server, was
    /// already undone, or its server was removed since.
    case staleAction
    /// The title is empty after trimming.
    case emptyTitle
    /// The new title, trimmed, is the one the task already has.
    case unchangedTitle
    /// The task no longer has the title the rename or its undo started from.
    case staleTitle
}

struct SampleCompletion {
    let task: TaskID
    let workspace: WorkspaceID?
    let completedAt: Date
}

/// A rename that can be undone while the task still has the title it wrote.
struct SampleRename {
    let id: CommandID
    let task: TaskID
    /// The workspace the task was in, always a named one.
    let workspace: WorkspaceID?
    let title: String
}

extension AccountCoordinator {
    /// Adds a task to the sample data of `destination.owner`: into `project`, or into the
    /// Inbox of `destination.value` (`nil`: the default workspace). The project must
    /// belong to the same owner and lie in exactly that workspace.
    public func addSampleTask(title: String, to destination: Routed<WorkspaceID?>, project: ProjectRef?) async throws {
        guard !sampleWriteRunning else { throw SampleWriteError.busy }
        sampleWriteRunning = true
        defer { sampleWriteRunning = false }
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
                try checkedWorkspace(of: found.id, on: server, projects: projects) == workspace.id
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
        guard !sampleWriteRunning else { throw SampleWriteError.busy }
        sampleWriteRunning = true
        defer { sampleWriteRunning = false }
        let (server, repository, task, home) = try await sampleTask(ref, in: workspace)
        guard !task.isCompleted else { throw SampleWriteError.alreadyCompleted }
        guard !task.isRecurring else { throw SampleWriteError.repeating }
        let date = Date()
        let id = try await repository.perform(.complete(id: .generate(), taskID: task.id, completedAt: date))
        server.sampleCompletions[id] = SampleCompletion(task: task.id, workspace: home, completedAt: date)
        return Routed(id, owner: ref.owner)
    }

    /// Undoes a completion returned by ``completeSampleTask(_:in:)`` on the same server
    /// instance, once.
    public func undoSampleCompletion(_ ref: Routed<CommandID>) async throws {
        guard !sampleWriteRunning else { throw SampleWriteError.busy }
        sampleWriteRunning = true
        defer { sampleWriteRunning = false }
        let target = try sampleTarget(ref.owner).server
        guard let action = target.sampleCompletions[ref.value] else { throw SampleWriteError.staleAction }
        let (server, repository, task, _) = try await sampleTask(
            TaskRef(action.task, owner: ref.owner), in: action.workspace)
        guard server === target, task.completedAt == action.completedAt else { throw SampleWriteError.staleAction }
        try await repository.undoSample(ref.value, of: task)
        server.sampleCompletions[ref.value] = nil
    }

    /// Renames `ref` in the sample data of its owner, when it is a task of exactly
    /// `workspace` (`nil`: the default workspace) whose title still is `oldTitle`.
    /// - Returns: the rename, for ``undoSampleRename(_:)``.
    public func renameSampleTask(
        _ ref: TaskRef, in workspace: WorkspaceID?, from oldTitle: String, to title: String
    ) async throws -> Routed<CommandID> {
        guard !sampleWriteRunning else { throw SampleWriteError.busy }
        sampleWriteRunning = true
        defer { sampleWriteRunning = false }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SampleWriteError.emptyTitle }
        let (server, repository, task, home) = try await sampleTask(ref, in: workspace)
        guard task.title == oldTitle else { throw SampleWriteError.staleTitle }
        guard trimmed != oldTitle else { throw SampleWriteError.unchangedTitle }
        let id = try await repository.renameSample(task, to: trimmed)
        server.sampleRenames.append(SampleRename(id: id, task: task.id, workspace: home, title: trimmed))
        return Routed(id, owner: ref.owner)
    }

    /// Undoes a rename returned by ``renameSampleTask(_:in:from:to:)`` on the same server
    /// instance, once. Refused when the task was renamed again, moved to another workspace
    /// or deleted since; several renames of one task are undone newest first.
    public func undoSampleRename(_ ref: Routed<CommandID>) async throws {
        guard !sampleWriteRunning else { throw SampleWriteError.busy }
        sampleWriteRunning = true
        defer { sampleWriteRunning = false }
        let target = try sampleTarget(ref.owner).server
        guard let rename = target.sampleRenames.first(where: { $0.id == ref.value }) else {
            throw SampleWriteError.staleAction
        }
        guard target.sampleRenames.last(where: { $0.task == rename.task })?.id == rename.id else {
            throw SampleWriteError.staleTitle
        }
        let (server, repository, task, _) = try await sampleTask(
            TaskRef(rename.task, owner: ref.owner), in: rename.workspace)
        guard server === target else { throw SampleWriteError.staleAction }
        guard task.title == rename.title else { throw SampleWriteError.staleTitle }
        try await repository.undoSample(rename.id, of: task)
        server.sampleRenames.removeAll { $0.id == rename.id }
    }

    // MARK: Guards

    /// The task `ref`, not deleted and in exactly `workspace` with all its parents, plus
    /// that workspace's ID. Nothing suspends after the last check.
    private func sampleTask(
        _ ref: TaskRef, in workspace: WorkspaceID?
    ) async throws -> (server: Server, repository: FixtureRepository, task: TaskItem, workspace: WorkspaceID?) {
        let (server, repository) = try sampleTarget(ref.owner)
        guard let task = try await repository.currentTask(ref.value), !task.isDeleted else {
            throw SampleWriteError.missingTask
        }
        let projects = try await repository.currentProjects()
        var parents: [TaskID: TaskItem] = [:]
        var next = task.parentID
        while let id = next {
            guard parents[id] == nil, parents.count < 64,
                let parent = try await repository.currentTask(id), !parent.isDeleted
            else { throw SampleWriteError.missingTask }
            parents[id] = parent
            next = parent.parentID
        }
        let current = try sampleTarget(ref.owner)
        guard current.server === server else { throw SampleWriteError.missingServer }
        let target = try sampleWorkspace(workspace, on: server, projects: projects)
        for row in [task] + Array(parents.values) {
            if let project = row.projectID {
                guard try checkedWorkspace(of: project, on: server, projects: projects) == target.id else {
                    throw SampleWriteError.missingTask
                }
            } else if let space = row.workspaceID, space != target.id {
                throw SampleWriteError.missingTask
            }
        }
        guard target.partition.workspace(ofTask: task, parent: { parents[$0] }) == target.id else {
            throw SampleWriteError.missingTask
        }
        return (server, repository, task, target.id)
    }

    /// The attached sample server of `owner` and its in-memory repository, after every
    /// coordinator-wide check. Called again after each suspension.
    private func sampleTarget(_ owner: RouteOwner) throws -> (server: Server, repository: FixtureRepository) {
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

    /// The read partition falls back to the default for a missing workspace. Before
    /// writing, verify the entire project path and its root's original assignment.
    private func checkedWorkspace(of id: ProjectID, on server: Server, projects: [Project]) throws -> WorkspaceID {
        var seen = Set<ProjectID>()
        var next = id
        while seen.count < 64, seen.insert(next).inserted,
            let project = projects.first(where: { $0.id == next }), !project.isArchived
        {
            if let parent = project.parentID {
                next = parent
                continue
            }
            if let workspace = server.workspaces.first(where: { space in
                project.workspaceID.map { $0 == space.id } ?? space.isDefault
            }) {
                return workspace.id
            }
            break
        }
        throw SampleWriteError.missingDestination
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

extension FixtureRepository {
    /// Checks and writes in one step on the actor (samples have no latency), so that a
    /// change made after the coordinator read `seen` is never overwritten.
    fileprivate func renameSample(_ seen: TaskItem, to title: String) async throws -> CommandID {
        try checkSample(seen)
        let changes = TaskChanges(title: FieldChange(old: seen.title, new: title))
        return try await perform(.update(id: .generate(), taskID: seen.id, changes: changes))
    }

    fileprivate func undoSample(_ id: CommandID, of seen: TaskItem) async throws {
        try await undoTaskCommand(id) { current, team in
            guard current == seen else { throw SampleWriteError.staleAction }
            guard team.canWriteTasks(in: seen.projectID) else {
                throw CommandError.unsupported(seen.id, .readOnlyProject)
            }
        }
    }

    private func checkSample(_ seen: TaskItem) throws {
        let stored: TaskItem? = task(seen.id)
        guard let stored, !stored.isDeleted, stored.projectID == seen.projectID,
            stored.workspaceID == seen.workspaceID, stored.parentID == seen.parentID
        else { throw SampleWriteError.missingTask }
        guard stored.title == seen.title else { throw SampleWriteError.staleTitle }
    }
}
#endif
