import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

@MainActor
@Suite("Server favorite routing")
struct ServerNavigationTests {
    private let owner = RouteOwner.account(AccountID(rawValue: "a"))
    private let other = RouteOwner.account(AccountID(rawValue: "b"))
    private let personal = Workspace(id: "personal", name: "Home", isDefault: true)
    private let team = Workspace(id: "team", name: "Work")
    private let child = Project(id: "child", name: "Child", parentID: "parent")
    private let parent = Project(id: "parent", name: "Parent", workspaceID: "team")

    @Test(
        "Temporary switch blockers have their own recovery messages",
        arguments: [
            (ServerChangeError.busy, ServerSwitchProblem.busy),
            (.unsavedEdits, .drafts), (.extensionSavesWaiting, .extensionSaves),
            (.unknownServer, .unavailable), (.unavailable, .unavailable),
        ])
    func switchBlockers(error: ServerChangeError, problem: ServerSwitchProblem) {
        #expect(ServerSwitchProblem(error) == problem)
    }

    @Test("An inactive workspace opens its Inbox only under the exact account and a current membership")
    func workspaceRoute() {
        let request = ServerNavigation.Request(workspace: team.id, owner: owner)
        #expect(request.destination == .inbox)
        for workspaces in [[personal, team], [team]] {
            let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: personal.id)
            #expect(ServerNavigation.canOpen(request, owner: owner, scope: scope))
            #expect(!ServerNavigation.canOpen(request, owner: other, scope: scope))
        }
        for workspaces in [[personal], [], [Workspace(id: team.id, name: "enc:v1:hidden")]] {
            let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: team.id)
            #expect(!ServerNavigation.canOpen(request, owner: owner, scope: scope))
        }
    }

    @Test("The parent determines the target, independent of the current selection")
    func route() {
        let request = ServerNavigation.Request(project: ProjectRef(child.id, owner: owner), workspace: team.id)
        let scope = WorkspaceScope(workspaces: [personal, team], projects: [parent, child], chosen: personal.id)
        #expect(ServerNavigation.canOpen(request, owner: owner, scope: scope))
        #expect(!ServerNavigation.canOpen(request, owner: other, scope: scope))
        #expect(!ServerNavigation.canOpen(request, owner: .demo, scope: scope))
    }

    @Test("A missing or moved project and a removed workspace never fall back")
    func stale() {
        let request = ServerNavigation.Request(project: ProjectRef(child.id, owner: owner), workspace: team.id)
        var archived = child
        archived.isArchived = true
        for items in [[child], [parent], [parent, archived], [Project(id: "child", name: "Moved")]] {
            let scope = WorkspaceScope(workspaces: [personal, team], projects: items, chosen: nil)
            #expect(!ServerNavigation.canOpen(request, owner: owner, scope: scope))
        }
        let removed = WorkspaceScope(workspaces: [personal], projects: [parent, child], chosen: nil)
        #expect(!ServerNavigation.canOpen(request, owner: owner, scope: removed))
    }

    @Test("An unknown parent, a cycle or an unknown workspace cannot redirect to the default")
    func malformed() {
        let request = ServerNavigation.Request(project: ProjectRef(child.id, owner: owner), workspace: personal.id)
        let cycle = Project(id: "parent", name: "Cycle", parentID: "child")
        let foreign = Project(id: "parent", name: "Unknown", workspaceID: "other")
        for items in [[child], [cycle, child], [foreign, child]] {
            let scope = WorkspaceScope(workspaces: [personal, team], projects: items, chosen: nil)
            #expect(!ServerNavigation.canOpen(request, owner: owner, scope: scope))
        }
    }

    @Test("An inactive result must still belong to its own account and workspace, including through parents")
    func taskRoute() {
        let request = ServerNavigation.Request(source: WorkspaceRef(team.id, owner: owner), action: .task("t"))
        let scope = WorkspaceScope(workspaces: [personal, team], projects: [parent, child], chosen: team.id)
        let task = TaskItem(id: "t", title: "Work", parentID: "root", createdAt: Date())
        var root = TaskItem(id: "root", title: "Parent", projectID: child.id, createdAt: Date())
        let chain = [task.id: task, root.id: root]
        #expect(ServerNavigation.canOpenTask(request, owner: owner, scope: scope, tasks: chain))
        #expect(!ServerNavigation.canOpenTask(request, owner: other, scope: scope, tasks: chain))
        #expect(!ServerNavigation.canOpenTask(request, owner: owner, scope: scope, tasks: [task.id: task]))
        root.projectID = nil
        func valid() -> Bool {
            ServerNavigation.canOpenTask(request, owner: owner, scope: scope, tasks: [task.id: task, root.id: root])
        }
        #expect(!valid())
        root.workspaceID = team.id
        #expect(valid())
        root.parentID = task.id
        #expect(!valid())
        root.parentID = nil
        root.deletedAt = Date()
        #expect(!valid())
        root.deletedAt = nil
        root.title = "enc:v1:hidden"
        #expect(!valid())
    }

    @Test("An account without a workspace cannot silently acquire a new destination")
    func capture() {
        let request = ServerNavigation.Request(source: WorkspaceRef(nil, owner: owner), action: .capture)
        let empty = WorkspaceScope(workspaces: [], projects: [], chosen: nil)
        let added = WorkspaceScope(workspaces: [personal], projects: [], chosen: nil)
        #expect(ServerNavigation.canOpen(request, owner: owner, scope: empty))
        #expect(!ServerNavigation.canOpen(request, owner: other, scope: empty))
        #expect(!ServerNavigation.canOpen(request, owner: owner, scope: added))
    }
}

#if os(macOS) || targetEnvironment(simulator)
/// A favorite, a workspace or a server whose sign-in stopped working leads to that sign-in and
/// then on to what was chosen (issue #57). Nobody is signed out on the way, and nothing opens
/// that was not chosen. Invented servers, every one with the same project ID.
@MainActor
@Suite("Signing in on the way to another server")
struct ServerNavigationSignInTests {
    private let session: AccountSession
    private let accounts: AppAccounts
    private let navigation = ServerNavigation()
    private let home = AccountID(rawValue: "Home")
    private let work = AccountID(rawValue: "Work")
    private let club = AccountID(rawValue: "Club")

    init() async throws {
        let servers: [(String, AccountStatus)] = [("Home", .active), ("Work", .active), ("Club", .tokenRejected)]
        session = try SwitchingFixture.session(
            of: servers.map { name, status in
                .init(
                    name, status: status,
                    repository: FixtureRepository(projects: [Project(id: "p", name: "\(name) p")], tasks: []))
            })
        accounts = AppAccounts.make(fixtures: session)
        await session.waitUntilOpened()
    }

    private func favorite(on account: AccountID) -> ServerNavigation.Request {
        .init(project: ProjectRef("p", owner: .account(account)), workspace: nil)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return true
    }

    /// Every account is still signed in, whichever is open.
    private func expectNobodySignedOut() {
        #expect(session.enrolledAccounts.map(\.id) == [home, work, club])
    }

    /// Chooses the favorite on Club and answers the question with Sign In.
    private func signInToClub() async throws {
        navigation.open(favorite(on: club), accounts: accounts)
        let offer = try #require(navigation.signInOffer)
        navigation.acceptSignIn(offer, accounts: accounts)
        #expect(navigation.openingAccount == club)
        #expect(await eventually { session.gate.isRenewingSignIn })
        #expect(session.account?.id == club)
        #expect(!navigation.isOpeningServer)
    }

    private func finishSignIn() async throws {
        let flow = try #require(session.gate.signIn)
        // The server's own address is filled in: the user confirms it and pastes a new token.
        #expect(flow.serverText == session.account?.account.server.signInText)
        await flow.submitServer()
        flow.apiToken = "ot_renewed-fixture"
        await flow.submitAPIToken()
        #expect(flow.step == .done)
        flow.finish()
    }

    @Test("The window asks before it signs in, and does nothing when the user declines")
    func asks() async throws {
        let request = favorite(on: club)
        navigation.open(request, accounts: accounts)
        #expect(navigation.signInOffer?.request == request)
        #expect(navigation.signInOffer?.server.id == club)
        #expect(!navigation.failed, "A question, not an error")
        navigation.signInOffer = nil
        try await Task.sleep(for: .milliseconds(100))
        #expect(session.account?.id == home)
        #expect(navigation.pending == nil)
        #expect(!navigation.isOpeningServer)
        #expect(!navigation.hasChosenAnotherServer)
        expectNobodySignedOut()
    }

    @Test("After the sign-in the chosen project opens")
    func follows() async throws {
        try await signInToClub()
        #expect(navigation.pending == nil, "Not before the sign-in has succeeded")
        try await finishSignIn()
        #expect(await eventually { navigation.pending != nil })
        #expect(navigation.pending?.owner == .account(club))
        #expect(navigation.pending?.project == "p")
        #expect(session.account?.status == .active)
        #expect(!navigation.failed)
        expectNobodySignedOut()
    }

    @Test("Closing the sign-in drops the choice; a later sign-in leads nowhere")
    func cancelled() async throws {
        try await signInToClub()
        session.gate.cancelSignInAgain()
        try await Task.sleep(for: .milliseconds(100))
        #expect(navigation.pending == nil)
        #expect(!navigation.failed)
        #expect(session.account?.id == club)
        expectNobodySignedOut()

        await session.gate.signInAgain()
        try await finishSignIn()
        #expect(await eventually { session.account?.status == .active })
        try await Task.sleep(for: .milliseconds(100))
        #expect(navigation.pending == nil)
    }

    @Test("Another choice during the sign-in replaces the first one")
    func replaced() async throws {
        try await signInToClub()
        session.gate.cancelSignInAgain()
        navigation.open(favorite(on: work), accounts: accounts)
        #expect(await eventually { navigation.pending != nil })
        #expect(navigation.pending?.owner == .account(work))
        #expect(session.account?.id == work)
        expectNobodySignedOut()
    }

    @Test("Choosing the server itself signs in to it, and opens no project")
    func server() async throws {
        navigation.switchServer(to: club, accounts: accounts)
        #expect(navigation.signInOffer == nil, "Its row says Sign In Again")
        #expect(await eventually { session.gate.isRenewingSignIn })
        #expect(session.account?.id == club)
        try await finishSignIn()
        #expect(await eventually { session.account?.status == .active })
        try await Task.sleep(for: .milliseconds(100))
        #expect(navigation.pending == nil)
        #expect(!navigation.failed)
        expectNobodySignedOut()
    }

    @Test("The open server's own sign-in starts without a switch")
    func openServer() async throws {
        navigation.switchServer(to: club, accounts: accounts)
        #expect(await eventually { session.gate.isRenewingSignIn })
        session.gate.cancelSignInAgain()
        let repository = accounts.repositoryID
        navigation.switchServer(to: club, accounts: accounts)
        #expect(await eventually { session.gate.isRenewingSignIn })
        #expect(accounts.repositoryID == repository)
        #expect(session.account?.id == club)
    }

    /// Its database opens only after a complete sign-in (issue #81). The stored status stays
    /// "active", so only the gate knows.
    @Test("The open server's encryption is confirmed by its own sign-in too")
    func openServerEncryption() async throws {
        session.gate.markEncryptionUnconfirmed()
        navigation.switchServer(to: home, accounts: accounts)
        #expect(await eventually { session.gate.isRenewingSignIn })
        #expect(session.account?.id == home)
        #expect(session.account?.status == .active)
        #expect(!navigation.failed)
        #expect(!navigation.hasChosenAnotherServer)
        expectNobodySignedOut()
    }

    @Test("A server that can be opened opens without a question")
    func noQuestion() async throws {
        navigation.open(favorite(on: work), accounts: accounts)
        #expect(navigation.signInOffer == nil)
        #expect(navigation.openingAccount == work)
        #expect(await eventually { navigation.pending?.owner == .account(work) })
        #expect(navigation.openingAccount == nil)
        #expect(navigation.hasChosenAnotherServer, "It stays after the switch")
        expectNobodySignedOut()
    }

    // The list of a tapped widget (issue #128).

    private func openWidget(_ place: WidgetListPlace) -> TaskLists {
        let lists = TaskLists(repository: accounts.repository, owner: .account(home))
        navigation.open(widgetList: place, in: lists, accounts: accounts) { Issue.record("Not the Inbox") }
        return lists
    }

    @Test("A widget's project opens in its account, once it was looked up")
    func widgetProject() async throws {
        let lists = openWidget(.project("p", namesake: nil))
        #expect(await eventually { navigation.pending != nil })
        #expect(navigation.pending?.project == "p")
        #expect(navigation.pending?.owner == lists.owner)
        #expect(!navigation.failed)
    }

    @Test("A widget's project that is gone, or another one with its ID, is an error and opens nothing else")
    func widgetProjectGone() async throws {
        for place in [WidgetListPlace.project("gone", namesake: nil), .project("p", namesake: "earlier")] {
            _ = openWidget(place)
            #expect(await eventually { navigation.failed })
            #expect(navigation.pending == nil)
            #expect(session.account?.id == home)
        }
    }

    @Test("What the user chose meanwhile wins over the widget's list")
    func widgetReplaced() async throws {
        _ = openWidget(.project("gone", namesake: nil))
        navigation.open(favorite(on: home), accounts: accounts)
        try await Task.sleep(for: .milliseconds(100))
        #expect(navigation.pending?.owner == .account(home))
        #expect(navigation.pending?.project == "p")
        #expect(!navigation.failed)
    }

    @Test("A server that signed out meanwhile is an error, not a sign-in")
    func signedOut() {
        navigation.open(favorite(on: AccountID(rawValue: "Gone")), accounts: accounts)
        #expect(navigation.signInOffer == nil)
        #expect(navigation.failed)
        #expect(session.account?.id == home)
    }
}
#endif
