// Labs only (docs/labs-access.md): no Release build contains this file's code.
#if DEBUG
import Foundation
import Observation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

/// Owns the concurrent repositories of the internal tester. Only the visible test
/// screen runs them. The shipping account, widgets and other system surfaces
/// never follow this coordinator.
@Observable
@MainActor
public final class AccountCoordinator {
    public enum Failure: Error, Equatable {
        case storage, identity, capacity, missing, pendingChanges, busy
    }

    @Observable
    @MainActor
    public final class Server: Identifiable {
        public nonisolated let id: RouteOwner
        public let name: String
        public let repository: WorkspaceScopedRepository
        public private(set) var projects: [Project] = []
        public private(set) var workspaces: [Workspace] = []
        public private(set) var status = RepositoryStatus()
        public fileprivate(set) var needsLogin: Bool
        @ObservationIgnored var sampleCompletions: [CommandID: SampleCompletion] = [:]
        /// Renames of sample tasks that can still be undone, oldest first.
        @ObservationIgnored var sampleRenames: [SampleRename] = []
        fileprivate let session: AccountSyncSession
        @ObservationIgnored private var observers: [Task<Void, Never>] = []

        fileprivate init(_ account: StoredAccount, session: AccountSyncSession, choices: any WorkspaceChoiceStore) {
            self.session = session
            id = .account(account.id)
            name = account.account.server.signInText
            needsLogin = account.status != .active
            let selection = WorkspaceSelection(account: account.id.rawValue, store: choices)
            repository = WorkspaceScopedRepository(base: session.opened.repository, selection: selection)
        }

        fileprivate func observe() {
            let base = repository.base
            observers = [
                Task { [weak self] in
                    for await items in base.projects() {
                        guard !Task.isCancelled else { return }
                        self?.projects = items.active
                    }
                },
                Task { [weak self] in
                    for await spaces in base.workspaces() {
                        guard !Task.isCancelled else { return }
                        self?.workspaces = spaces.sortedForSwitcher()
                        self?.workspace = WorkspaceScope.resolve(self?.repository.selection.chosen, in: spaces)
                    }
                },
                Task { [weak self] in
                    for await status in base.status() {
                        guard !Task.isCancelled else { return }
                        self?.status = status
                    }
                },
            ]
        }

        public private(set) var workspace: WorkspaceID?

        fileprivate func choose(_ id: WorkspaceID) {
            repository.selection.choose(id)
            workspace = id
        }

        public func workspaceName(for project: ProjectID) -> String? {
            let partition = WorkspacePartition(workspaces: workspaces, projects: projects)
            let id = partition.workspace(ofProject: project)
            return workspaces.first { $0.id == id }?.name
        }

        fileprivate func setActive(_ active: Bool) {
            if !needsLogin {
                if active { session.channels.resume() } else { session.channels.pause(because: .offline) }
            }
            session.channels.sync.setSceneActive(active)
            session.channels.live.setEnabled(active)
        }

        fileprivate func stop() -> SyncTarget? {
            for observer in observers { observer.cancel() }
            observers.removeAll()
            setActive(false)
            session.channels.pause(because: .offline)
            return session.stop()
        }
    }

    public private(set) var servers: [Server] = []
    public private(set) var selected: RouteOwner?
    public private(set) var unavailable: [String] = []
    public private(set) var busy = false
    public private(set) var active = false
    private let manager: AccountManager
    private let transport: any HTTPTransport
    private let open: AccountSession.OpenRepository
    private let choices: any WorkspaceChoiceStore
    public private(set) var isSample = false
    public var isClosed: Bool { closed }
    @ObservationIgnored var sampleWriteRunning = false
    private var closed = false
    public static let limit = 2

    init(
        manager: AccountManager, transport: any HTTPTransport,
        choices: any WorkspaceChoiceStore = InMemoryWorkspaceChoiceStore(),
        open: @escaping AccountSession.OpenRepository
    ) throws {
        guard manager.allowsMultipleAccounts, manager.isStoreAvailable else { throw Failure.storage }
        self.manager = manager
        self.transport = transport
        self.choices = choices
        self.open = open
        for account in manager.accounts {
            do { try attach(account) } catch { unavailable.append(account.account.server.signInText) }
        }
        selected = manager.currentAccount.map { .account($0.id) }
    }

    private func attach(_ account: StoredAccount) throws {
        guard servers.count < Self.limit else { throw Failure.capacity }
        let channels = AccountSyncChannels(transport: PausableTransport(transport))
        if let error = account.status.error {
            channels.pause(because: error)
        } else if !active {
            channels.pause(because: .offline)
        }
        guard let client = manager.client(for: account, transport: channels.transport) else { throw Failure.storage }
        let opened = try open(account, client, manager.databaseURL(for: account.id))
        let session = AccountSyncSession(owner: account.id, opened: opened, channels: channels)
        let server = Server(account, session: session, choices: choices)
        servers.append(server)
        server.observe()
        session.start { [weak self, weak server] id, error in
            guard let self, let server, self.servers.contains(where: { $0 === server }),
                let error, !server.needsLogin
            else { return }
            if let status = self.manager.markNeedsSignIn(id, because: error) {
                server.needsLogin = true
                server.session.channels.pause(because: status.error ?? error)
            }
        }
        server.setActive(active)
    }

    public func retry(_ name: String) throws {
        guard !busy, !closed, unavailable.contains(name),
            let account = manager.accounts.first(where: { $0.account.server.signInText == name })
        else { throw Failure.missing }
        try attach(account)
        unavailable.removeAll { $0 == name }
    }

    /// Enrol a distinct origin or renew the exact identity. Never replace the
    /// existing local store with another user of the same host.
    public func connect(_ result: SignInResult, renewing owner: RouteOwner? = nil) throws {
        guard !busy, !closed else { throw Failure.busy }
        guard !isSample else { throw Failure.identity }
        guard let user = result.account.userID, !user.isEmpty else { throw Failure.identity }
        let saved: (account: StoredAccount, problem: AccountStorageError?)
        if let owner {
            guard case let .account(id) = owner, manager.enrolment(of: result) == .renewal(id) else {
                throw Failure.identity
            }
            saved = try manager.renew(id, with: result)
        } else {
            guard !manager.accounts.contains(where: { $0.account.server == result.account.server }) else {
                throw Failure.identity
            }
            guard manager.accounts.count < Self.limit else { throw Failure.capacity }
            saved = try manager.add(result)
        }
        if let server = servers.first(where: { $0.session.owner == saved.account.id }) {
            server.needsLogin = false
            if active { server.session.channels.resume() } else { server.session.channels.pause(because: .offline) }
            if active { Task { await server.session.channels.sync.refresh() } }
        } else {
            do { try attach(saved.account) } catch {
                unavailable.append(saved.account.account.server.signInText)
                throw Failure.storage
            }
        }
        selected = manager.currentAccount.map { .account($0.id) }
        if saved.problem != nil { throw Failure.storage }
    }

    public func select(_ owner: RouteOwner, workspace: WorkspaceID? = nil) throws {
        guard !busy, !closed, let server = servers.first(where: { $0.id == owner }) else { throw Failure.missing }
        if let workspace, !server.workspaces.contains(where: { $0.id == workspace }) { throw Failure.missing }
        let result = try manager.select(server.session.owner)
        selected = owner
        if let error = result.account.status.error {
            server.needsLogin = true
            server.session.channels.pause(because: error)
        }
        if let workspace { server.choose(workspace) }
        if result.problem != nil { throw Failure.storage }
    }

    public func resolve(_ ref: ProjectRef) -> Server? {
        servers.first { $0.id == ref.owner && $0.projects.contains { $0.id == ref.value } }
    }

    public func setActive(_ value: Bool) {
        guard !closed, value != active else { return }
        active = value
        for server in servers { server.setActive(value) }
    }

    /// A manual refresh uses one slot. While backgrounded there are no timers
    /// or event streams, and the next foreground trigger catches up.
    public func refresh() async {
        guard active, !busy else { return }
        busy = true
        defer { busy = false }
        for server in servers {
            guard active, !Task.isCancelled else { return }
            await server.session.channels.sync.refresh()
        }
    }

    public func remove(_ owner: RouteOwner) async throws {
        guard !closed, !busy, let server = servers.first(where: { $0.id == owner }) else { throw Failure.missing }
        busy = true
        defer { busy = false }
        let base = server.repository.base
        if let live = base as? LiveRepository {
            guard try await live.unsentChangeCount() == 0 else { throw Failure.pendingChanges }
        } else if await UnsentChanges.count(in: base) != 0 {
            throw Failure.pendingChanges
        }
        guard !closed, !Task.isCancelled else { throw Failure.busy }
        let id = server.session.owner
        let recorded = manager.beginRemoval(id)
        servers.removeAll { $0 === server }
        if selected == owner { selected = nil }
        choices.setChosenWorkspace(nil, for: id.rawValue)
        await server.stop()?.cancelScheduledRuns()
        let finished = await manager.finishPendingSignOuts()
        guard recorded && finished else { throw Failure.storage }
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        active = false
        let targets = servers.compactMap { $0.stop() }
        servers = []
        selected = nil
        for target in targets { await target.cancelScheduledRuns() }
    }
}

extension AccountCoordinator {
    /// This directory is a sibling of the shipping account directory. Its
    /// credentials must have a distinct service because each manager removes
    /// unrecognised credentials at launch.
    public static func labs(presenter: any AccessLoginPresenter) throws -> (AccountCoordinator, LiveSignInService) {
        let directory = try LiveAccounts.defaultDirectory().appendingPathComponent("MultiServerLabs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try AccountManager.excludeFromBackupOnDisk(directory)
        let network = URLSessionTransport()
        #if canImport(Security)
        let credentials = KeychainCredentialStore(service: RetiredLabsCredentials.service)
        let manager = AccountManager(
            registry: LiveAccounts.registry(in: directory), credentials: credentials, presenter: presenter,
            transport: network, dataDirectory: directory.appendingPathComponent("Accounts", isDirectory: true),
            allowsMultipleAccounts: true)
        let coordinator = try AccountCoordinator(
            manager: manager, transport: network, choices: UserDefaultsWorkspaceChoiceStore()
        ) { account, client, database in
            guard let database else { throw Failure.storage }
            return try OpenedRepository.live(databaseAt: database, client: client, userID: account.account.userID)
        }
        let service = LiveSignInService(transport: network, presenter: presenter)
        return (coordinator, service)
        #else
        throw Failure.storage
        #endif
    }

    /// The sample accounts intentionally use identical object and user IDs.
    /// No client is attached to either fixture, so no network request can start.
    public static func samples() throws -> AccountCoordinator {
        let network = URLSessionTransport()
        let credentials = InMemoryCredentialStore()
        let accounts = try ["Alpha", "Beta"].map { name in
            let server = try ServerAddress(parsing: name.lowercased() + ".example.test")
            let id = AccountID(rawValue: "labs-sample-" + name)
            try credentials.setCredential(StoredCredential(value: "fixture"), .openTodoToken, for: id)
            return StoredAccount(
                id: id,
                account: SignedInAccount(
                    server: server, connectionMode: .tunnelOnly, accountName: name, userID: "user"),
                signedInAt: Date())
        }
        let list = AccountList(accounts: accounts, currentID: accounts.first?.id, format: .multiple)
        let manager = AccountManager(
            registry: InMemoryAccountRegistry(list), credentials: credentials, presenter: nil,
            transport: network, allowsMultipleAccounts: true)
        let coordinator = try AccountCoordinator(manager: manager, transport: network) { account, _, _ in
            let name = account.account.accountName ?? ""
            let projects = [
                Project(id: "shared", name: "Launch"),
                Project(id: "checklist", name: "Checklist", position: 1, parentID: "shared"),
                Project(id: "planning", name: "Plan", workspaceID: "team"),
            ]
            let due = Due(date: CalendarDay(Date(), in: .current))
            let tasks = [
                TaskItem(
                    id: "one", title: name + " · Launch", due: due, projectID: "shared", assigneeID: "user",
                    createdAt: Date(), position: 1),
                TaskItem(
                    id: "two", title: name + " · Plan", due: due, projectID: "planning", assigneeID: "user",
                    createdAt: Date(), position: 2),
                TaskItem(id: "three", title: name + " · Inbox", createdAt: Date(), position: 3),
            ]
            return OpenedRepository(
                repository: FixtureRepository(
                    projects: projects, tasks: tasks,
                    workspaces: [
                        Workspace(id: "default", name: "Personal", isDefault: true),
                        Workspace(id: "team", name: "Team"),
                    ], team: Team(me: "user")))
        }
        coordinator.isSample = true
        return coordinator
    }
}
#endif
