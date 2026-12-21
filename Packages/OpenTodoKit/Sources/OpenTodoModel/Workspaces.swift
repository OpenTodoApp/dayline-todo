import Foundation

// Workspaces (issue #196): what the switcher lists and how the lists are partitioned.
// The facts and their sources are in docs/server-contract.md, "Workspaces". In short
// (upstream OpenTodo v1.15.0): a workspace is a directory, not a sync scope. Projects,
// labels and tasks without a project carry `workspace_id` (absent or null: the account's
// default workspace), and the device partitions what it shows. The choice of workspace is
// device state, never synced. An account with one workspace sees everything.

/// One workspace of the account, as the sync exchange lists it (`workspaces[]`: `id`,
/// `name`, `icon`, `color`, `default`, `role`; members and groups are not modelled).
public struct Workspace: Identifiable, Hashable, Sendable, Codable {
    public var id: WorkspaceID
    /// The name, 1 to 60 characters. The default workspace is called "Personal" until
    /// renamed; the switcher translates that untouched name (``usesTranslatedDefaultName``).
    public var name: String
    /// A colour exactly as the server sends it (format unknown, like ``Project/color``),
    /// or `nil`.
    public var color: String?
    /// An icon name from the web app's catalogue, or `nil`. Kept, not shown: the catalogue
    /// is the web app's, not SF Symbols.
    public var icon: String?
    /// `true` for the account's default workspace: exactly one per account, and where
    /// everything without a `workspace_id` belongs.
    public var isDefault: Bool
    /// `owner`, `admin` or `member` (an open set); `nil` when not sent.
    public var role: String?

    public init(
        id: WorkspaceID, name: String, color: String? = nil, icon: String? = nil, isDefault: Bool = false,
        role: String? = nil
    ) {
        self.id = id
        self.name = name
        self.color = color
        self.icon = icon
        self.isDefault = isDefault
        self.role = role
    }

    /// The name upstream gives every account's first workspace until it is renamed
    /// (openspec/specs/workspaces/spec.md v1.15.0, "Workspace entity").
    public static let untouchedDefaultName = "Personal"

    /// `true` when the switcher shows a translated name: the default workspace whose name
    /// is still the untouched "Personal" (upstream web/src/lib/workspaces.ts v1.15.0,
    /// `workspaceLabel`). Any other name is shown as it is.
    public var usesTranslatedDefaultName: Bool {
        isDefault && name == Self.untouchedDefaultName
    }
}

extension Array where Element == Workspace {
    /// The order the switcher lists them: the default workspace first, then by name, then
    /// by ID (upstream web/src/lib/workspaces.ts v1.15.0, `sortWorkspaces`).
    public func sortedForSwitcher() -> [Workspace] {
        sorted { a, b in
            if a.isDefault != b.isDefault { return a.isDefault }
            let byName = a.name.localizedStandardCompare(b.name)
            if byName != .orderedSame { return byName == .orderedAscending }
            return a.id < b.id
        }
    }
}

/// Places projects, labels and tasks in the account's workspaces: a port of upstream's
/// `Partition` (web/src/lib/workspaces.ts v1.15.0, pinned against the server by
/// internal/sync/testdata/workspaces_fixture.json):
/// - an absent or null `workspace_id` means the default workspace;
/// - a workspace this account is not in (not received yet, or a project shared from
///   another account's workspace) reads as the default workspace;
/// - a sub-project follows its root ancestor; a missing parent ends the chain;
/// - a task with a known project follows the project, else its parent task, else its own
///   value.
/// Parent chains are cut after 64 steps, as upstream, so a cycle cannot loop.
public struct WorkspacePartition: Sendable {
    /// The default workspace; `nil` before the first sync that lists workspaces.
    public let defaultID: WorkspaceID?
    private let known: Set<WorkspaceID>
    private let projects: [ProjectID: Project]

    /// The longest parent chain walked (upstream's `MAX_DEPTH`).
    static let maxDepth = 64

    public init(workspaces: [Workspace], projects: [Project]) {
        defaultID = workspaces.first(where: \.isDefault)?.id
        known = Set(workspaces.map(\.id))
        self.projects = Dictionary(projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// An absent, unknown or foreign workspace ID reads as the default.
    public func own(_ id: WorkspaceID?) -> WorkspaceID? {
        guard let id, known.contains(id) else { return defaultID }
        return id
    }

    /// Whether `id` names a project this partition knows.
    public func knows(_ id: ProjectID) -> Bool { projects[id] != nil }

    /// The workspace of a project: its root ancestor's own value. An unknown project reads
    /// as the default.
    public func workspace(ofProject id: ProjectID) -> WorkspaceID? {
        guard var current = projects[id] else { return defaultID }
        var depth = 0
        while depth < Self.maxDepth, let parentID = current.parentID, let parent = projects[parentID] {
            current = parent
            depth += 1
        }
        return own(current.workspaceID)
    }

    /// The workspace of a task: its project's when the project is known, else its parent
    /// task's (found with `parent`), else its own value.
    /// - Parameter parent: Looks up a task by ID; `nil` ends the chain.
    public func workspace(ofTask task: TaskItem, parent: (TaskID) -> TaskItem?) -> WorkspaceID? {
        var current = task
        for _ in 0..<Self.maxDepth {
            if let projectID = current.projectID, knows(projectID) {
                return workspace(ofProject: projectID)
            }
            guard let parentID = current.parentID, let next = parent(parentID) else { break }
            current = next
        }
        return own(current.workspaceID)
    }

    /// The workspace of a label: its own value.
    public func workspace(ofLabel label: TaskLabel) -> WorkspaceID? {
        own(label.workspaceID)
    }
}

/// What the lists show: every workspace's data, or only one workspace's.
///
/// Built from the account's workspaces (the sync exchange's directory), its projects (for
/// the sub-project and task rules of ``WorkspacePartition``) and this device's stored
/// choice. "An account with one workspace sees everything" (upstream
/// web/src/lib/workspaces.ts v1.15.0, `partitioned`): with fewer than two workspaces
/// nothing is filtered and the switcher is hidden.
public struct WorkspaceScope: Sendable {
    /// The account's workspaces in switcher order (``Array/sortedForSwitcher()``).
    public let workspaces: [Workspace]
    /// The workspace the lists show; `nil` while nothing is filtered.
    public let current: WorkspaceID?
    /// The same complete snapshot used to resolve parent projects, before workspace filtering.
    public let allProjects: [Project]
    public let partition: WorkspacePartition

    /// - Parameter chosen: This device's stored choice; one that no longer exists (left,
    ///   removed, deleted) falls back to the default workspace (upstream `resolveCurrent`).
    public init(workspaces: [Workspace], projects: [Project], chosen: WorkspaceID?) {
        let sorted = workspaces.sortedForSwitcher()
        self.workspaces = sorted
        allProjects = projects
        partition = WorkspacePartition(workspaces: sorted, projects: projects)
        if sorted.count > 1 {
            current = Self.resolve(chosen, in: sorted)
        } else {
            current = nil
        }
    }

    /// Everything, unfiltered: an account without workspaces or with one.
    public static let everything = WorkspaceScope(workspaces: [], projects: [], chosen: nil)

    /// The stored choice when it still exists, else the default workspace, else the first.
    public static func resolve(_ chosen: WorkspaceID?, in workspaces: [Workspace]) -> WorkspaceID? {
        if let chosen, workspaces.contains(where: { $0.id == chosen }) { return chosen }
        return workspaces.first(where: \.isDefault)?.id ?? workspaces.first?.id
    }

    /// `true` when the lists show one workspace: the account has two or more.
    public var isPartitioned: Bool { current != nil }

    /// The current workspace, `nil` while nothing is filtered.
    public var currentWorkspace: Workspace? {
        guard let current else { return nil }
        return workspaces.first { $0.id == current }
    }

    /// The `workspace_id` a new task without a project gets here: the current workspace's
    /// ID, or `nil` in the default workspace and while nothing is filtered, so the op
    /// footprint stays as it was ("null for the default workspace, so devices from before
    /// the change and the default by absence agree", upstream `workspaceIdFor`).
    public var workspaceIDForNewItems: WorkspaceID? {
        guard let workspace = currentWorkspace, !workspace.isDefault else { return nil }
        return workspace.id
    }

    // MARK: Filters

    /// Whether `project` belongs to the current workspace (always, while nothing is
    /// filtered).
    public func contains(_ project: Project) -> Bool {
        guard let current else { return true }
        return partition.workspace(ofProject: project.id) == current
    }

    /// Whether `label` belongs to the current workspace.
    public func contains(_ label: TaskLabel) -> Bool {
        guard let current else { return true }
        return partition.workspace(ofLabel: label) == current
    }

    /// Whether `task` belongs to the current workspace. `parent` finds a parent task for
    /// a task without a known project.
    public func contains(_ task: TaskItem, parent: (TaskID) -> TaskItem? = { _ in nil }) -> Bool {
        guard let current else { return true }
        return partition.workspace(ofTask: task, parent: parent) == current
    }

    /// The projects of the current workspace, in the order given.
    public func projects(_ projects: [Project]) -> [Project] {
        guard isPartitioned else { return projects }
        return projects.filter(contains)
    }

    /// The labels of the current workspace, in the order given.
    public func labels(_ labels: [TaskLabel]) -> [TaskLabel] {
        guard isPartitioned else { return labels }
        return labels.filter(contains)
    }

    /// The tasks of the current workspace, in the order given. A parent is looked up in
    /// `tasks` first, then in `parents`.
    public func tasks(_ tasks: [TaskItem], parents: [TaskID: TaskItem] = [:]) -> [TaskItem] {
        guard isPartitioned else { return tasks }
        let byID = Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return tasks.filter { contains($0, parent: { byID[$0] ?? parents[$0] }) }
    }

    /// The parent IDs ``tasks(_:parents:)`` would need and `tasks` does not hold: of tasks
    /// whose project is not known here. Empty while nothing is filtered. Only direct
    /// parents: look up again for deeper chains.
    public func missingParents(of tasks: [TaskItem], known: [TaskID: TaskItem] = [:]) -> Set<TaskID> {
        guard isPartitioned else { return [] }
        let ids = Set(tasks.map(\.id))
        var missing: Set<TaskID> = []
        for task in tasks {
            if let projectID = task.projectID, partition.knows(projectID) { continue }
            if let parentID = task.parentID, !ids.contains(parentID), known[parentID] == nil {
                missing.insert(parentID)
            }
        }
        return missing
    }

    /// Today's buckets with only the current workspace's tasks.
    public func today(_ buckets: TodayBuckets, parents: [TaskID: TaskItem] = [:]) -> TodayBuckets {
        guard isPartitioned else { return buckets }
        let all = Dictionary(buckets.all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            .merging(parents, uniquingKeysWith: { first, _ in first })
        return TodayBuckets(
            overdue: tasks(buckets.overdue, parents: all), today: tasks(buckets.today, parents: all),
            evening: tasks(buckets.evening, parents: all))
    }

    /// Upcoming's days with only the current workspace's tasks; a day left without tasks
    /// is dropped (a day is never empty).
    public func upcoming(_ days: [UpcomingDay], parents: [TaskID: TaskItem] = [:]) -> [UpcomingDay] {
        guard isPartitioned else { return days }
        let all = Dictionary(days.flatMap(\.tasks).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            .merging(parents, uniquingKeysWith: { first, _ in first })
        return days.compactMap { day in
            let kept = tasks(day.tasks, parents: all)
            return kept.isEmpty ? nil : UpcomingDay(day: day.day, tasks: kept)
        }
    }

    /// The open-task counts of the current workspace: the Inbox and Today (with Overdue)
    /// counted from those lists already filtered by ``tasks(_:parents:)`` and
    /// ``today(_:parents:)``, and the projects of the current workspace only. A project's
    /// own list needs no filter: its tasks follow it.
    public func counts(
        _ counts: OpenTaskCounts, inbox: [TaskItem], today: TodayBuckets
    ) -> OpenTaskCounts {
        guard isPartitioned else { return counts }
        var result = counts
        result.inbox = inbox.count
        result.today = today.count
        result.overdue = today.overdue.count
        result.projects = counts.projects.filter { includesProject($0.key) }
        result.completedProjects = counts.completedProjects.map(completedCounts)
        return result
    }

    /// The completed tasks per project, of the current workspace's projects only.
    public func completedCounts(_ counts: [ProjectID: Int]) -> [ProjectID: Int] {
        guard isPartitioned else { return counts }
        return counts.filter { includesProject($0.key) }
    }

    private func includesProject(_ id: ProjectID) -> Bool {
        partition.knows(id) && partition.workspace(ofProject: id) == current
    }
}
