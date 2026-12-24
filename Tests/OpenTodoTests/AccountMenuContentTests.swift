#if os(iOS)
import Observation
import OpenTodoFeatures
import OpenTodoFixtures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// iOS starts an open menu over when one of its rows changes. Counts wait for it to close, and
/// nothing else does (`AccountMenuContent`, `ServerSwitcherContent`). Invented data only.
@MainActor
@Suite("The account menu's rows while it is open")
struct AccountMenuContentTests {
    @MainActor private final class MenuState { var isOpen = false }

    private let personal = Workspace(id: "personal", name: "Everyday", isDefault: true)
    private let garden = Workspace(id: "garden", name: "Garden")

    private func wait(_ comment: Comment, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition(), comment)
    }

    /// The menu's content for these numbers of Inbox tasks per workspace.
    private func content(_ inbox: KeyValuePairs<WorkspaceID, Int>, current: WorkspaceID) -> ServerSwitcherContent {
        ServerSwitcherContent(
            workspaces: inbox.map { id, count in
                .init(workspace: Workspace(id: id, name: id.rawValue), counts: WorkspaceCounts(inbox: count))
            }, current: current)
    }

    private func inbox(_ menu: AccountMenuContent) -> [Int]? { menu.shown?.workspaces.map(\.counts.inbox) }

    @Test("New counts show at once, wait while a menu is open, and the latest show once it has closed")
    func counts() async throws {
        let state = MenuState()
        let menu = AccountMenuContent(interval: .milliseconds(5))
        menu.isMenuOpen = { state.isOpen }
        menu.update(content(["a": 1, "b": 0], current: "a"))
        #expect(inbox(menu) == [1, 0])

        state.isOpen = true
        menu.update(content(["a": 2, "b": 0], current: "a"))
        try await Task.sleep(for: .milliseconds(50))
        menu.update(content(["a": 3, "b": 1], current: "a"))
        try await Task.sleep(for: .milliseconds(50))
        #expect(inbox(menu) == [1, 0])

        state.isOpen = false
        try await wait("The menu closed") { inbox(menu) == [3, 1] }

        // And the next time.
        menu.update(content(["a": 4, "b": 1], current: "a"))
        #expect(inbox(menu) == [4, 1])
    }

    @Test("An open menu is updated only for what it shows, and then at once")
    func openMenu() async throws {
        let state = MenuState()
        let menu = AccountMenuContent(interval: .milliseconds(5))
        menu.isMenuOpen = { state.isOpen }
        menu.update(content(["a": 1, "b": 0], current: "a"))
        state.isOpen = true

        let updates = MenuState()
        withObservationTracking {
            _ = menu.shown
        } onChange: {
            MainActor.assumeIsolated { updates.isOpen = true }
        }
        menu.update(content(["a": 2, "b": 0], current: "a"))
        #expect(!updates.isOpen, "A count alone does not touch the menu")

        // The choice, a new workspace, and one that is gone.
        menu.update(content(["a": 2, "b": 0], current: "b"))
        #expect(updates.isOpen)
        #expect(menu.shown?.current == "b")
        menu.update(content(["a": 2, "b": 0, "c": 7], current: "b"))
        #expect(inbox(menu) == [1, 0, 7])
        menu.update(content(["b": 0], current: "b"))
        #expect(menu.shown?.workspaces.map(\.id) == ["b"])
        state.isOpen = false
    }

    @Test("With the counts it opened with, a new task changes no row, and another workspace does")
    func openWorkspaces() async throws {
        let repository = WorkspaceScopedRepository(
            base: FixtureRepository(projects: [], tasks: [], workspaces: [personal, garden]),
            selection: WorkspaceSelection(account: "test", store: InMemoryWorkspaceChoiceStore()))
        let model = WorkspaceSwitcherModel(repository: repository)
        let run = Task { await model.run() }
        defer { run.cancel() }
        try await wait("Two workspaces") { model.isVisible }
        let opened = ServerSwitcherContent(accounts: nil, workspaces: model)
        #expect(opened.workspaces.map(\.id) == [personal.id, garden.id])
        #expect(opened.current == personal.id)

        _ = try await repository.create(TaskDraft(title: "Water the beds"))
        try await wait("The task is counted") { model.counts(for: personal.id).inbox == 1 }
        let grown = ServerSwitcherContent(accounts: nil, workspaces: model)
        #expect(grown != opened)
        #expect(grown.showing(opened.counts) == opened)
        #expect(grown.showing([:]) == grown, "A row without a count has its current one")

        #expect(model.choose(garden.id))
        let chosen = ServerSwitcherContent(accounts: nil, workspaces: model).showing(opened.counts)
        #expect(chosen != opened)
        #expect(chosen.current == garden.id)
    }

    @Test("The sidebar's header is made again only when it says something else")
    func sidebarHeader() {
        let model = WorkspaceSwitcherModel(repository: FixtureRepository(projects: [], tasks: []))
        func header(
            _ server: String = "Home", needSignIn: [String] = [], hasSyncProblem: Bool = false,
            workspaces: WorkspaceSwitcherModel? = nil
        ) -> AccountSidebarHeader {
            AccountSidebarHeader(
                account: .placeholder, hasSyncProblem: hasSyncProblem,
                place: AccountPlace(server: server, address: "home.example.test", needSignIn: needSignIn),
                workspaces: workspaces ?? model
            ) {}
        }
        #expect(header() == header())
        #expect(header() != header("Work"))
        #expect(header() != header(needSignIn: ["Work"]))
        #expect(header() != header(hasSyncProblem: true))
        let other = WorkspaceSwitcherModel(repository: FixtureRepository(projects: [], tasks: []))
        #expect(header() != header(workspaces: other))
    }

    #if targetEnvironment(simulator)
    @Test("Another server's counts wait too, but a workspace that is gone is gone")
    func otherServers() async throws {
        let session = try SwitchingFixture.session(
            of: ["Home", "Work"].map { .init($0, repository: FixtureRepository(projects: [], tasks: [])) })
        await session.waitUntilOpened()
        let accounts = AppAccounts.make(fixtures: session)
        let model = WorkspaceSwitcherModel(repository: accounts.repository)
        #expect(model.switches(accounts.repository))
        let other = try #require(session.enrolledAccounts.first { $0.id != session.account?.id })
        let directory = accounts.workspaceDirectory
        directory.reconcile(accounts: session.enrolledAccounts)

        directory.update(account: other, workspaces: [personal, garden], counts: [garden.id: .init(inbox: 1)])
        let opened = ServerSwitcherContent(accounts: accounts, workspaces: model)
        #expect(opened.hasSeveralServers)
        #expect(opened.open?.id == session.account?.id)
        #expect(opened.others.map(\.id) == [other.id])
        #expect(opened.counts[WorkspaceRef(garden.id, owner: .account(other.id))]?.inbox == 1)

        directory.update(account: other, workspaces: [personal, garden], counts: [garden.id: .init(inbox: 2)])
        let grown = ServerSwitcherContent(accounts: accounts, workspaces: model)
        #expect(grown != opened)
        #expect(grown.showing(opened.counts) == opened)

        directory.update(account: other, workspaces: [personal], counts: [:])
        let shrunk = ServerSwitcherContent(accounts: accounts, workspaces: model).showing(opened.counts)
        #expect(shrunk.others.first?.rows.map(\.id) == [personal.id])

        // The sign-in has no workspaces to go to.
        #expect(ServerSwitcherContent(accounts: accounts, workspaces: nil).others.first?.rows.isEmpty == true)
    }
    #endif
}
#endif
