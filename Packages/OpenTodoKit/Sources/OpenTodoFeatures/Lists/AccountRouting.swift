import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// Whose data a window shows (issue #54): a signed-in account, or data that belongs to no
/// server (the demo, the fixtures).
///
/// Server IDs are only unique within one account: two servers can hold a project `p1` and a
/// task `t1` each. Everything that outlives a view (a stored sidebar selection, a stored
/// navigation path, a dragged task, a request to open a task) therefore names its owner,
/// and is only acted on by a window of that owner. The wire IDs stay as they are.
public enum RouteOwner: Hashable, Sendable {
    /// A signed-in account, by the app's local ID (never its server or its name).
    case account(AccountID)
    /// The demo data shown while signed out (issue #193).
    case demo
    /// Fixture data: previews, tests and the `--fixtures` launch.
    case fixtures
}

extension RouteOwner: Codable {
    private static let accountPrefix = "account:"

    /// One string. The prefix keeps an account whose ID reads "demo" apart from the demo.
    public var storageValue: String {
        switch self {
        case let .account(id): Self.accountPrefix + id.rawValue
        case .demo: "local:demo"
        case .fixtures: "local:fixtures"
        }
    }

    /// The owner stored as ``storageValue``; `nil` for anything else, an account without
    /// an ID included.
    public init?(storageValue: String) {
        switch storageValue {
        case "local:demo":
            self = .demo
        case "local:fixtures":
            self = .fixtures
        default:
            guard storageValue.hasPrefix(Self.accountPrefix) else { return nil }
            let id = String(storageValue.dropFirst(Self.accountPrefix.count))
            guard !id.isEmpty else { return nil }
            self = .account(AccountID(rawValue: id))
        }
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let owner = RouteOwner(storageValue: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown route owner")
        }
        self = owner
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(storageValue)
    }
}

/// A value together with the owner it belongs to: a task or project ID that is only
/// meaningful in that owner's data.
public struct Routed<Value: Hashable & Sendable>: Hashable, Sendable {
    public let owner: RouteOwner
    public let value: Value

    public init(_ value: Value, owner: RouteOwner) {
        self.owner = owner
        self.value = value
    }
}

extension Routed: Codable where Value: Codable {}

/// A task of one owner.
public typealias TaskRef = Routed<TaskID>
/// A project of one owner.
public typealias ProjectRef = Routed<ProjectID>

// MARK: - The Mac's stored sidebar selection

/// What a window shows after reading its stored sidebar selection, and why.
public struct SidebarRestoration: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        /// The stored list, of this owner (or a list every owner has).
        case restored
        /// A project stored by a build before issue #54, without an owner: nothing says
        /// whose it is, so it is not opened.
        case rejectedLegacy
        /// A project of another owner. It is never looked up here, even when this owner
        /// has a project with the same ID.
        case rejectedOtherOwner
        /// Nothing this build can read.
        case unreadable
    }

    /// The list to show: the stored one, or Today.
    public let item: SidebarItem
    public let outcome: Outcome

    public init(item: SidebarItem, outcome: Outcome) {
        self.item = item
        self.outcome = outcome
    }
}

extension SidebarItem {
    /// Whether the item names an object of one owner (a project) rather than a list every
    /// owner has (Inbox, Today, …).
    public var namesObject: Bool {
        if case .project = self { return true }
        return false
    }

    /// The item for scene storage, with the owner whose window stored it.
    public func stored(for owner: RouteOwner) -> String {
        let stored = StoredSidebarItem(version: StoredSidebarItem.currentVersion, owner: owner, item: rawValue)
        guard let data = try? JSONEncoder().encode(stored), let text = String(data: data, encoding: .utf8) else {
            // Encoding strings cannot fail; a list without an object is safe as it is.
            return namesObject ? SidebarItem.today.rawValue : rawValue
        }
        return text
    }

    /// The list a window of `owner` shows for `stored`, a value of ``stored(for:)`` or the
    /// plain ``rawValue`` an earlier build stored.
    ///
    /// Inbox, Today and the other lists every owner has are restored whoever stored them.
    /// A project is restored only when this owner stored it; otherwise the window opens
    /// Today. It never falls back to a project with the same ID of this owner.
    public static func restoring(_ stored: String, for owner: RouteOwner) -> SidebarRestoration {
        if let legacy = SidebarItem(rawValue: stored) {
            return legacy.namesObject
                ? SidebarRestoration(item: .today, outcome: .rejectedLegacy)
                : SidebarRestoration(item: legacy, outcome: .restored)
        }
        guard let data = stored.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(StoredSidebarItem.self, from: data),
            decoded.version == StoredSidebarItem.currentVersion,
            let item = SidebarItem(rawValue: decoded.item)
        else { return SidebarRestoration(item: .today, outcome: .unreadable) }
        guard item.namesObject, decoded.owner != owner else {
            return SidebarRestoration(item: item, outcome: .restored)
        }
        return SidebarRestoration(item: .today, outcome: .rejectedOtherOwner)
    }
}

private struct StoredSidebarItem: Codable {
    static let currentVersion = 1

    var version: Int
    var owner: RouteOwner
    var item: String
}

// MARK: - The iPhone's stored navigation

extension ListRoute {
    /// Whether the route names an object of one owner (a project, task or label).
    public var namesObject: Bool {
        switch self {
        case .project, .task, .label: true
        case .completed, .trash, .projectOverview, .filters, .reporting, .assigned: false
        }
    }
}

extension NavigationState {
    /// The state without anything that names an object of one owner: each path ends before
    /// its first project, task or label, and no scroll position is kept (they are task and
    /// project IDs). Keep the tab, but clear the previous account’s search text.
    public var withoutObjectRoutes: NavigationState {
        var state = NavigationState(selection: selection)
        for (destination, path) in paths {
            state.setPath(Array(path.prefix { !$0.namesObject }), for: destination)
        }
        return state
    }

    /// The state as data for scene storage, with the owner whose window stored it.
    public func encoded(for owner: RouteOwner, exposure: AccountContentExposure = .allowed) -> Data? {
        let owned = OwnedNavigation(version: OwnedNavigation.currentVersion, owner: owner, state: restorable(exposure))
        return try? JSONEncoder().encode(owned)
    }

    /// Scene storage is outside the account database. Never persist search text for a
    /// restricted session, or restore text saved by an earlier build or before encryption.
    private func restorable(_ exposure: AccountContentExposure) -> NavigationState {
        guard exposure == .restricted else { return self }
        var state = self
        state.searchQuery = ""
        return state
    }

    /// The state a window of `owner` restores from `data`.
    ///
    /// This owner's routes survive. State of another owner, and state an earlier
    /// build stored without an owner (``encoded()``), comes back as ``withoutObjectRoutes``:
    /// the tab, but no search text, project, task or label, so none is looked up in
    /// another owner's data. Missing or damaged data gives the default state.
    public static func decoded(
        from data: Data?, for owner: RouteOwner, exposure: AccountContentExposure = .allowed
    ) -> NavigationState {
        guard let data else { return NavigationState() }
        if let owned = try? JSONDecoder().decode(OwnedNavigation.self, from: data) {
            guard owned.version == OwnedNavigation.currentVersion else { return NavigationState() }
            return owned.owner == owner ? owned.state.restorable(exposure) : owned.state.withoutObjectRoutes
        }
        return decoded(from: data).withoutObjectRoutes
    }
}

private struct OwnedNavigation: Codable {
    /// 3: the owner (issue #54). 2 and earlier are ``NavigationState/encoded()``.
    static let currentVersion = 3

    var version: Int
    var owner: RouteOwner
    var state: NavigationState
}

// MARK: - Drops

/// Decides whether dragged tasks may be dropped into a window (issue #54). A drop is
/// refused as a whole, before anything is read or written, unless every dragged task
/// belongs to the window's owner.
public enum DropRouting {
    public enum Refusal: Error, Hashable, Sendable {
        /// Nothing was dragged.
        case empty
        /// Tasks of more than one owner in one drag.
        case mixedOwners
        /// Tasks of another owner than the window's.
        case otherOwner
    }

    /// The task a drop of `tasks` into a window of `owner` moves (the first, as the lists
    /// take one task per drop), or why the drop is refused.
    public static func task(of tasks: [TaskRef], droppedInto owner: RouteOwner) -> Result<TaskID, Refusal> {
        guard let first = tasks.first else { return .failure(.empty) }
        guard tasks.allSatisfy({ $0.owner == first.owner }) else { return .failure(.mixedOwners) }
        guard first.owner == owner else { return .failure(.otherOwner) }
        return .success(first.value)
    }
}

/// Tells the user why a drop moved nothing: a dragged task belongs to another account
/// (issue #54). It keeps only that it happened, neither the tasks nor their account, so a
/// window can't show anything of another account's data.
@Observable
@MainActor
public final class RefusedDropNotice {
    /// Whether the window shows the notice. Dismissing it sets this back.
    public var isShown = false

    public init() {}

    /// Notes a drop that ``DropRouting`` refused. Only for tasks already dropped, never while
    /// they are dragged over a window. A drag without tasks says nothing about an account.
    func note(_ refusal: DropRouting.Refusal) {
        switch refusal {
        case .mixedOwners, .otherOwner: isShown = true
        case .empty: break
        }
    }
}

extension TaskLists {
    /// `task` with this window's owner, for a drag or anything else that outlives the view.
    public func ref(_ task: TaskID) -> TaskRef {
        TaskRef(task, owner: owner)
    }

    /// Whether `ref` belongs to this window's owner, so its ID may be looked up here.
    public func owns<Value>(_ ref: Routed<Value>) -> Bool {
        ref.owner == owner
    }

    /// The task a drop of `tasks` moves, as stored now: `nil` (the drop does nothing) when
    /// the drop is refused (``DropRouting``), or the task is gone or may not be moved
    /// (``canMove(_:)``). Tasks of another owner are never looked up in this repository;
    /// ``refusedDrop`` then tells the user.
    public func droppedTask(_ tasks: [TaskRef]) async -> TaskItem? {
        // A single-row target validates the whole drag but only moves its first ID.
        guard let first = await droppedTasks(tasks).first, first.id == tasks.first?.value else { return nil }
        return first
    }

    /// Individual task reads span all workspaces. Re-check the whole selection at
    /// drop time, including inherited workspaces and projects lost since drag start.
    func acceptsDrag(_ tasks: [TaskItem]) async -> Bool {
        guard !tasks.isEmpty, !Task.isCancelled else { return false }
        let base = repository.unscoped
        guard let projects = try? await base.currentProjects() else { return false }
        let active = Set(projects.active.map(\.id))
        guard tasks.allSatisfy({ $0.projectID.map(active.contains) ?? true }) else { return false }
        guard let scoped = repository as? WorkspaceScopedRepository else { return true }
        guard let spaces = await currentValue(of: base.workspaces()) else { return false }
        let choice = scoped.selection.chosen
        let scope = WorkspaceScope(workspaces: spaces, projects: projects, chosen: choice)
        let parents = await ParentResolver(base: base).parents(of: tasks, in: scope)
        guard !Task.isCancelled, scoped.selection.chosen == choice,
            scope.missingParents(of: tasks + Array(parents.values)).isEmpty,
            parents.values.allSatisfy({ $0.projectID.map(active.contains) ?? true })
        else { return false }
        return scope.tasks(tasks, parents: parents).count == tasks.count
    }
}
