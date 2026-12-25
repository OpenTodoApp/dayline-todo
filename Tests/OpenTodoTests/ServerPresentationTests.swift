import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// What the app says of the signed-in servers (issue #57): their state, where a favorite leads,
/// the default for new tasks, and the Mac's header. Invented data only.
@MainActor
@Suite("What the app says of its servers")
struct ServerPresentationTests {
    private let home: StoredAccount
    private let work: StoredAccount
    /// Its token stopped working.
    private let club: StoredAccount
    private let favorites = ServerFavorites(store: TransientSidebarStore())
    private let personal = Workspace(id: "personal", name: "Everyday", isDefault: true)
    private let garden = Workspace(id: "garden", name: "Garden")

    init() throws {
        func account(_ id: String, status: AccountStatus = .active) throws -> StoredAccount {
            StoredAccount(
                id: AccountID(rawValue: id),
                account: SignedInAccount(
                    server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                    accountName: id.capitalized, userID: "user-of-\(id)", encryptionEnabled: false),
                status: status, signedInAt: Date(timeIntervalSince1970: 0))
        }
        home = try account("home")
        work = try account("work")
        club = try account("club", status: .tokenRejected)
        favorites.reconcile(accounts: [home, work, club])
    }

    // MARK: Status

    /// This device knows only of the open server whether it can be reached.
    @Test("Offline is said of the open server only, and an expired sign-in of any")
    func status() {
        func kind(_ status: AccountStatus, open: Bool, offline: Bool) -> ServerStatus.Kind {
            ServerStatus(status: status, isOpen: open, isOffline: offline).kind
        }
        #expect(kind(.active, open: true, offline: false) == .open)
        #expect(kind(.active, open: true, offline: true) == .offline)
        #expect(kind(.active, open: false, offline: true) == .signedIn)
        for offline in [true, false] {
            for open in [true, false] {
                #expect(kind(.tokenRejected, open: open, offline: offline) == .needsSignIn)
                #expect(kind(.accessExpired, open: open, offline: offline) == .needsSignIn)
            }
        }
        // Colour alone never says it.
        #expect(ServerStatus(status: .tokenRejected, isOpen: false, isOffline: false).symbol != nil)
        #expect(ServerStatus(status: .active, isOpen: true, isOffline: false).symbol == nil)
    }

    #if os(macOS) || targetEnvironment(simulator)
    /// The stored status of the account stays (issue #81), so only its gate says it.
    @Test("An encryption to confirm needs the open server's sign-in, and no other's")
    func encryptionUnconfirmed() async throws {
        let session = try SwitchingFixture.session(
            of: ["Home", "Work"].map { .init($0, repository: FixtureRepository(projects: [], tasks: [])) })
        await session.waitUntilOpened()
        let accounts = AppAccounts.make(fixtures: session)
        func kinds() -> [ServerStatus.Kind] {
            session.enrolledAccounts.map { ServerStatus.of($0, in: accounts).kind }
        }
        #expect(kinds() == [.open, .signedIn])
        session.gate.markEncryptionUnconfirmed()
        #expect(kinds() == [.needsSignIn, .signedIn])
        #expect(session.enrolledAccounts.allSatisfy { $0.status == .active })
    }
    #endif

    // MARK: Favorites

    /// The open account's workspaces, Garden chosen.
    private func workspaces() async throws -> WorkspaceSwitcherModel {
        let repository = WorkspaceScopedRepository(
            base: FixtureRepository(projects: [], tasks: [], workspaces: [personal, garden]),
            selection: WorkspaceSelection(account: "home", store: InMemoryWorkspaceChoiceStore(["home": "garden"])))
        let model = WorkspaceSwitcherModel(repository: repository)
        let run = Task { await model.run() }
        defer { run.cancel() }
        let deadline = ContinuousClock.now + .seconds(10)
        while model.currentWorkspace?.id != garden.id, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(model.currentWorkspace?.id == garden.id)
        return model
    }

    private func place(
        of project: String, on account: StoredAccount, workspace: WorkspaceID?, workspaces: WorkspaceSwitcherModel?
    ) throws -> FavoritePlace {
        let accounts = [home, work, club]
        favorites.toggle(account: account, project: Project(id: "p", name: project), workspace: workspace)
        defer { favorites.remove(ProjectRef("p", owner: .account(account.id))) }
        let row = try #require(favorites.rows(for: accounts).first { $0.ref.owner == .account(account.id) })
        return FavoritePlace(row, accounts: accounts, open: home.id, workspaces: workspaces)
    }

    @Test("A favorite names its place only where it leads away, but always for VoiceOver and the tooltip")
    func favoritePlace() async throws {
        let workspaces = try await workspaces()
        let here = try place(of: "Beds", on: home, workspace: garden.id, workspaces: workspaces)
        #expect(here.line == nil)
        #expect(here.title == "Beds, Home")

        let otherWorkspace = try place(of: "Books", on: home, workspace: personal.id, workspaces: workspaces)
        #expect(otherWorkspace.line != nil)
        #expect(otherWorkspace.title == "Books, Home · Everyday")

        // The same workspace ID on another server is another workspace.
        let otherServer = try place(of: "Beds", on: work, workspace: garden.id, workspaces: workspaces)
        #expect(otherServer.line != nil)
        #expect(otherServer.title == "Beds, Work")
        #expect(!otherServer.needsSignIn)

        let expired = try place(of: "Party", on: club, workspace: nil, workspaces: workspaces)
        #expect(expired.line != nil)
        #expect(expired.needsSignIn)

        // iPhone's Projects tab gives no workspaces: every row names its server.
        let named = try place(of: "Beds", on: home, workspace: garden.id, workspaces: nil)
        #expect(named.line != nil)
    }

    // MARK: Default for new tasks

    @Test("A default that is gone shows as unavailable, and no other Inbox takes its place")
    func captureDefault() {
        let store = ServerViewStore(fileURL: nil)
        store.reconcile(accounts: [home, work])
        let chosen = WorkspaceRef(garden.id, owner: .account(work.id))
        let other = WorkspaceRef(personal.id, owner: .account(home.id))
        #expect(CaptureDefaultSection.choice(in: store, among: [chosen, other]) == .ask)

        store.setCaptureDefault(chosen)
        #expect(CaptureDefaultSection.choice(in: store, among: [chosen, other]) == .inbox(chosen))
        #expect(CaptureDefaultSection.choice(in: store, among: nil) == .inbox(chosen), "Not known yet")
        #expect(CaptureDefaultSection.choice(in: store, among: [other]) == .lost)
        #expect(CaptureDefaultSection.choice(in: store, among: []) == .lost)

        // Its account signed out.
        store.reconcile(accounts: [home])
        #expect(CaptureDefaultSection.choice(in: store, among: [other]) == .lost)
        #expect(store.views.captureDefault == nil)
    }

    #if os(macOS) || targetEnvironment(simulator)
    @Test("The default for new tasks is offered from two servers on, and with one only when there is one")
    func captureDefaultIsNeeded() async throws {
        func accounts(_ names: String...) async throws -> AppAccounts {
            let session = try SwitchingFixture.session(
                of: names.map { .init($0, repository: FixtureRepository(projects: [], tasks: [])) })
            await session.waitUntilOpened()
            return AppAccounts.make(fixtures: session)
        }
        #expect(!CaptureDefaultSection.isNeeded(nil))
        #expect(!CaptureDefaultSection.isNeeded(AppAccounts.make(.fixtures)))
        #expect(!CaptureDefaultSection.isNeeded(try await accounts("Home")))
        #expect(CaptureDefaultSection.isNeeded(try await accounts("Home", "Work")))
    }
    #endif

    // MARK: The Mac's header

    #if os(macOS)
    private func header(
        _ servers: [StoredAccount], opening: StoredAccount.ID? = nil, workspace: Workspace? = nil,
        offersWorkspaces: Bool = false, isOffline: Bool = false
    ) -> MacSidebarHeaderText? {
        MacSidebarHeaderText(
            servers: servers, current: servers.first, opening: opening, workspace: workspace,
            offersWorkspaces: offersWorkspaces, isOffline: isOffline, favorites: favorites)
    }

    @Test("One server with one workspace has no header; the demo data has none either")
    func noHeader() {
        #expect(header([home], workspace: personal) == nil)
        #expect(header([]) == nil)
    }

    @Test("The header names the server and the workspace, and once that the Mac is offline")
    func headerText() throws {
        let several = try #require(header([home, work], workspace: garden))
        #expect(several.title == "Home")
        #expect(several.subtitle == "Garden")
        #expect(several.accessibilityValue == "Home, Garden")

        // Without a workspace, the address says which server it is.
        #expect(try #require(header([home, work])).subtitle == "home.example.com")

        let offline = try #require(header([home, work], workspace: garden, isOffline: true)?.subtitle)
        #expect(offline.hasPrefix("Garden · "))

        let workspaces = try #require(header([home], workspace: garden, offersWorkspaces: true))
        #expect(workspaces.title == "Garden")
        #expect(workspaces.subtitle != nil)

        favorites.rename(home, to: "Library")
        #expect(header([home, work], workspace: garden)?.title == "Library")
    }

    @Test("The orange dot has words, for the open server too")
    func headerSignIn() throws {
        let other = try #require(header([home, club], workspace: garden))
        #expect(other.serversNeedingSignIn == ["Club"])
        #expect(other.accessibilityValue.contains("Club"))
        #expect(try #require(header([club, home])).serversNeedingSignIn == ["Club"])
        #expect(try #require(header([home, work])).serversNeedingSignIn.isEmpty)
    }

    @Test("While a server opens, the header names that one and no workspace of the other")
    func headerSwitching() throws {
        let opening = try #require(header([home, work], opening: work.id, workspace: garden))
        #expect(opening.isSwitching)
        #expect(opening.title.contains("Work"))
        #expect(!opening.title.contains("Home"))
        #expect(opening.subtitle == nil)
    }
    #endif
}
