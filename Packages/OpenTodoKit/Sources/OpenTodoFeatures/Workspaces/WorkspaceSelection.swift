import Foundation
import OpenTodoModel
import Synchronization

/// Where this device keeps the chosen workspace of each account (issue #196). "Each device
/// SHALL remember the current workspace (never synced …)" (upstream
/// openspec/specs/workspaces/spec.md v1.15.0, "The current workspace on a device").
public protocol WorkspaceChoiceStore: Sendable {
    /// The workspace chosen for `account` on this device, `nil` when none was chosen.
    func chosenWorkspace(for account: String) -> WorkspaceID?
    /// Stores the choice for `account`; `nil` forgets it.
    func setChosenWorkspace(_ id: WorkspaceID?, for account: String)
}

/// The choice in `UserDefaults`, one key per account, on this device only.
public struct UserDefaultsWorkspaceChoiceStore: WorkspaceChoiceStore, @unchecked Sendable {
    // `UserDefaults` is thread-safe; it is only not marked `Sendable` on every platform.
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// The `UserDefaults` key of an account's choice. The account key is the app's opaque
    /// local account ID, never a server address or a name.
    public static func key(for account: String) -> String {
        "workspace.current.\(account)"
    }

    public func chosenWorkspace(for account: String) -> WorkspaceID? {
        defaults.string(forKey: Self.key(for: account)).map { WorkspaceID($0) }
    }

    public func setChosenWorkspace(_ id: WorkspaceID?, for account: String) {
        if let id {
            defaults.set(id.rawValue, forKey: Self.key(for: account))
        } else {
            defaults.removeObject(forKey: Self.key(for: account))
        }
    }
}

/// The choice in memory: previews, tests and data that is not kept (the demo).
public final class InMemoryWorkspaceChoiceStore: WorkspaceChoiceStore {
    private let choices = Mutex<[String: WorkspaceID]>([:])

    public init(_ choices: [String: WorkspaceID] = [:]) {
        self.choices.withLock { $0 = choices }
    }

    public func chosenWorkspace(for account: String) -> WorkspaceID? {
        choices.withLock { $0[account] }
    }

    public func setChosenWorkspace(_ id: WorkspaceID?, for account: String) {
        choices.withLock { $0[account] = id }
    }
}

/// The workspace one account's windows show on this device: the stored choice, and a
/// stream of its changes for everything that filters by it.
///
/// The stored value is what the user picked; it may name a workspace that is gone. What
/// the lists show is resolved against the account's workspaces by ``WorkspaceScope``
/// (gone: the default workspace), and the stored choice is left as it is, so a workspace
/// that comes back (a membership restored) is shown again.
public final class WorkspaceSelection: Sendable {
    private struct State {
        var chosen: WorkspaceID?
        var observers: [UUID: AsyncStream<WorkspaceID?>.Continuation] = [:]
    }

    /// The account's opaque key in ``store``.
    public let account: String
    private let store: any WorkspaceChoiceStore
    private let state: Mutex<State>

    public init(account: String, store: any WorkspaceChoiceStore) {
        self.account = account
        self.store = store
        state = Mutex(State(chosen: store.chosenWorkspace(for: account)))
    }

    /// The stored choice, `nil` before the first.
    public var chosen: WorkspaceID? {
        state.withLock { $0.chosen }
    }

    /// Makes `id` the account's workspace on this device and tells every observer.
    public func choose(_ id: WorkspaceID) {
        let observers: [AsyncStream<WorkspaceID?>.Continuation]? = state.withLock { state in
            guard state.chosen != id else { return nil }
            state.chosen = id
            return Array(state.observers.values)
        }
        guard let observers else { return }
        store.setChosenWorkspace(id, for: account)
        for observer in observers { observer.yield(id) }
    }

    /// The stored choice right away, then every change, until the iterating task is
    /// cancelled.
    public func changes() -> AsyncStream<WorkspaceID?> {
        let (stream, continuation) = AsyncStream.makeStream(of: WorkspaceID?.self, bufferingPolicy: .bufferingNewest(1))
        let token = UUID()
        let current = state.withLock { state in
            state.observers[token] = continuation
            return state.chosen
        }
        continuation.yield(current)
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.observers.removeValue(forKey: token) }
        }
        return stream
    }
}

#if DEBUG
/// A Labs choice includes its owner even on servers without a workspace directory.
/// Revalidate at activation time because a menu or a favorite may outlive access.
@MainActor
extension AccountCoordinator {
    public var browsableServers: [Server] { servers.filter { !$0.needsLogin } }

    public var pickerServer: Server? {
        let available = browsableServers
        return available.first { $0.id == selected } ?? available.first
    }

    public func selectFromPicker(_ choice: Routed<WorkspaceID?>) throws {
        guard let server = browsableServers.first(where: { $0.id == choice.owner }),
            choice.value != nil || server.workspaces.isEmpty
        else { throw Failure.missing }
        try select(choice.owner, workspace: choice.value)
        guard !server.needsLogin else { throw Failure.missing }
    }

    /// The project observation is account-wide. Resolve its root before selecting so
    /// a pin also switches Today and Inbox on that server, including for subprojects.
    public func selectSidebarProject(_ ref: ProjectRef) throws {
        guard let server = resolve(ref), !server.needsLogin else { throw Failure.missing }
        let partition = WorkspacePartition(workspaces: server.workspaces, projects: server.projects)
        let workspace = partition.workspace(ofProject: ref.value) ?? server.workspaces.first?.id
        try selectFromPicker(Routed(workspace, owner: ref.owner))
    }
}
#endif
