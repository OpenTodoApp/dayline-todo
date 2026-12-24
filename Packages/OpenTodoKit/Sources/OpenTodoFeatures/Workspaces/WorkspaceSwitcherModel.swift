import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The workspaces in the header of the Mac sidebar and in the account menu of iPhone and iPad
/// (issues #196 and #57): the account's workspaces with their Inbox and Today counts, the
/// current one marked, and the choice.
///
/// Hidden while the account has fewer than two workspaces (``isVisible``): then every list
/// shows everything, as before. There is no "All": upstream has none ("Per-workspace
/// preferences … and a combined Today across workspaces" are non-goals,
/// openspec/changes/archive/2026-10-22-workspaces/design.md v1.15.0). Creating, renaming
/// and managing workspaces stays in the web app.
@Observable
@MainActor
public final class WorkspaceSwitcherModel {
    /// The account's workspaces in switcher order: the default first, then by name.
    public private(set) var workspaces: [Workspace] = []
    /// The workspace the lists show; `nil` while nothing is filtered.
    public private(set) var current: WorkspaceID?
    /// Open Inbox and Today tasks per workspace, for the switcher's rows.
    public private(set) var counts: [WorkspaceID: WorkspaceCounts] = [:]

    @ObservationIgnored private let repository: WorkspaceScopedRepository?
    @ObservationIgnored private var scope = WorkspaceScope.everything
    @ObservationIgnored private var inbox: [TaskItem] = []
    @ObservationIgnored private var today = TodayBuckets()

    /// - Parameter repository: A window's repository. Only a ``WorkspaceScopedRepository``
    ///   can switch; for any other the switcher stays hidden.
    public init(repository: any Repository) {
        self.repository = repository as? WorkspaceScopedRepository
    }

    /// `true` when the account has two or more workspaces.
    public var isVisible: Bool { workspaces.count > 1 && current != nil }

    /// The workspace the open projects, tasks and labels belong to: the current one, or an
    /// account's only one, so that adding a second does not count as a switch. `nil` until
    /// known and on a server without workspaces.
    public var scopeID: WorkspaceID? { current ?? workspaces.first?.id }

    /// The current workspace, `nil` while the switcher is hidden.
    public var currentWorkspace: Workspace? {
        guard let current else { return nil }
        return workspaces.first { $0.id == current }
    }

    /// The counts of one workspace (zero until known).
    public func counts(for id: WorkspaceID) -> WorkspaceCounts {
        counts[id] ?? WorkspaceCounts()
    }

    #if DEBUG
    /// A single workspace still needs a row when there is another server to choose.
    public static func showsPicker(for servers: [AccountCoordinator.Server]) -> Bool {
        servers.count > 1 || (servers.first?.workspaces.count ?? 0) > 1
    }

    #endif

    /// With no partition the account's entire list belongs to its one picker row.
    private var accountCounts = WorkspaceCounts()

    public func pickerCounts(for workspace: WorkspaceID?) -> WorkspaceCounts {
        guard isVisible, let workspace else { return accountCounts }
        return counts(for: workspace)
    }

    /// The current window already observes these three lists. Reuse its results for the
    /// server menu without starting any reads on inactive accounts.
    public struct PickerSnapshot: Equatable, Sendable {
        public let workspaces: [Workspace]
        public let counts: [WorkspaceID: WorkspaceCounts]
    }

    private var hasScope = false
    private var hasInbox = false
    private var hasToday = false

    public var pickerSnapshot: PickerSnapshot? {
        guard hasScope, hasInbox, hasToday else { return nil }
        if workspaces.count == 1, let workspace = workspaces.first {
            return PickerSnapshot(workspaces: workspaces, counts: [workspace.id: accountCounts])
        }
        return PickerSnapshot(workspaces: workspaces, counts: counts)
    }

    /// Whether these are the workspaces of `repository`. A menu can be older than the account
    /// the app has opened since.
    public func switches(_ repository: any Repository) -> Bool {
        self.repository === repository as AnyObject
    }

    /// Shows `id` in every list of this account's windows on this device and remembers it.
    /// - Returns: `true` when the workspace changed.
    @discardableResult
    public func choose(_ id: WorkspaceID) -> Bool {
        guard let repository, isVisible, id != current, workspaces.contains(where: { $0.id == id }) else {
            return false
        }
        repository.selection.choose(id)
        // The scope stream confirms it; set now so the menu's check moves at once.
        current = id
        return true
    }

    /// Observes the workspaces, the choice and the counts until the calling task is
    /// cancelled.
    public func run() async {
        guard let repository else { return }
        let base = repository.base
        await withDiscardingTaskGroup { group in
            group.addTask {
                for await scope in repository.scopes() { await self.apply(scope) }
            }
            group.addTask {
                for await tasks in base.inboxRows() { await self.apply(inbox: tasks) }
            }
            group.addTask {
                for await buckets in base.todayRows() { await self.apply(today: buckets) }
            }
        }
    }

    private func apply(_ scope: WorkspaceScope) {
        hasScope = true
        self.scope = scope
        workspaces = scope.workspaces
        current = scope.current
        recount()
    }

    private func apply(inbox: [TaskItem]) {
        hasInbox = true
        self.inbox = inbox
        recount()
    }

    private func apply(today: TodayBuckets) {
        hasToday = true
        self.today = today
        recount()
    }

    private func recount() {
        let total = WorkspaceCounts(inbox: inbox.count, today: today.all.count)
        if accountCounts != total { accountCounts = total }
        let counts = WorkspaceCounts.counting(inbox: inbox, today: today, in: scope)
        if counts != self.counts { self.counts = counts }
    }
}

/// The open tasks of one workspace's Inbox and Today (Overdue included), as the switcher
/// lists them ("It lists your workspaces with their Inbox and Today counts", upstream
/// docs/workspaces.md v1.15.0, "Switch").
public struct WorkspaceCounts: Hashable, Sendable {
    public var inbox: Int
    public var today: Int

    public init(inbox: Int = 0, today: Int = 0) {
        self.inbox = inbox
        self.today = today
    }

    /// Counts the account's whole Inbox and Today per workspace of `scope` (empty while
    /// the account has fewer than two workspaces). A parent task is looked up in the same
    /// list only, so a subtask whose parent is listed elsewhere counts by its own value.
    public static func counting(
        inbox: [TaskItem], today: TodayBuckets, in scope: WorkspaceScope
    ) -> [WorkspaceID: WorkspaceCounts] {
        guard scope.isPartitioned else { return [:] }
        var result = Dictionary(uniqueKeysWithValues: scope.workspaces.map { ($0.id, WorkspaceCounts()) })
        let inboxByID = Dictionary(inbox.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for task in inbox {
            if let id = scope.partition.workspace(ofTask: task, parent: { inboxByID[$0] }) {
                result[id]?.inbox += 1
            }
        }
        let todayByID = Dictionary(today.all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for task in today.all {
            if let id = scope.partition.workspace(ofTask: task, parent: { todayByID[$0] }) {
                result[id]?.today += 1
            }
        }
        return result
    }
}
