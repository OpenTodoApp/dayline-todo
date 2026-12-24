#if os(macOS)
import Foundation
import OpenTodoCredentials
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import Testing
@testable import OpenTodo

/// View › Switch Server, Combined Lists and Favorites, and Project › Add to Favorites: what
/// the sidebar offers with several servers, also while it is hidden (issues #57 and #61). And
/// View › Workspaces, with one server. Invented data only.
@Suite("Mac server commands")
@MainActor
struct MacServerCommandsTests {
    @MainActor
    private final class Ran {
        var commands: [MacWindowCommand] = []
    }

    private let home: StoredAccount
    private let work: StoredAccount
    /// Its token stopped working.
    private let club: StoredAccount
    private let directory = ServerWorkspaceDirectory()
    private let favorites = ServerFavorites(store: TransientSidebarStore())
    private let preferences = SidebarPreferences(store: TransientSidebarStore())
    private let personal = Workspace(id: "personal", name: "Everyday", isDefault: true)
    private let garden = Workspace(id: "garden", name: "Garden")
    private let kitchen = Project(id: "p1", name: "Kitchen")

    init() throws {
        func account(_ id: String, status: AccountStatus = .active) throws -> StoredAccount {
            StoredAccount(
                id: AccountID(rawValue: id),
                account: SignedInAccount(
                    server: try ServerAddress(parsing: "https://\(id).example.com"), connectionMode: .tunnelOnly,
                    accountName: id, userID: "user-of-\(id)", encryptionEnabled: false),
                status: status, signedInAt: Date(timeIntervalSince1970: 0))
        }
        home = try account("home")
        work = try account("work")
        club = try account("club", status: .tokenRejected)
        directory.reconcile(accounts: [home, work, club])
        favorites.reconcile(accounts: [home, work, club])
    }

    private func owner(_ account: StoredAccount) -> RouteOwner { .account(account.id) }

    /// The menu of a window that shows Home's lists.
    private func menu(
        _ accounts: [StoredAccount]? = nil, current: StoredAccount? = nil, owner: RouteOwner? = nil,
        offersCombinedLists: Bool = true, isBusy: Bool = false
    ) -> MacServerMenu? {
        MacServerMenu(
            accounts: accounts ?? [home, work, club], current: (current ?? home).id,
            owner: owner ?? .account(home.id), workspaces: [personal, garden], currentWorkspace: garden.id,
            directory: directory, favorites: favorites, preferences: preferences,
            offersCombinedLists: offersCombinedLists, isBusy: isBusy)
    }

    /// The workspaces in the menu of a window that shows Home's lists.
    private func workspaceMenu(
        _ accounts: [StoredAccount]? = nil, open: StoredAccount? = nil, owner: RouteOwner? = nil,
        showsContent: Bool = true, workspaces: [Workspace]? = nil, isBusy: Bool = false
    ) -> MacWorkspaceMenu? {
        MacWorkspaceMenu(
            accounts: accounts ?? [home], open: (open ?? home).id, owner: owner ?? .account(home.id),
            showsContent: showsContent, workspaces: workspaces ?? [personal, garden], current: garden.id,
            isBusy: isBusy)
    }

    private func makeWindow(
        _ menu: MacServerMenu? = nil, workspaces: MacWorkspaceMenu? = nil, ran: Ran, isCovered: Bool = false
    ) -> MacWindowCommands {
        let commands = MacWindowCommands(undo: MacUndoMenu(firstResponder: { nil }, send: { _ in }))
        commands.update(
            MacWindowMenu(offersNewTask: true, isCovered: isCovered, servers: menu, workspaces: workspaces)
        ) {
            ran.commands.append($0)
        }
        return commands
    }

    @Test("One server adds nothing to the menus")
    func singleServer() {
        favorites.toggle(account: home, project: kitchen, workspace: garden.id)
        #expect(menu([home]) == nil)
        #expect(menu([]) == nil)
        let ran = Ran()
        let window = makeWindow(menu([home]), ran: ran)
        for command in [
            MacServerCommand.showCombinedLists, .openWorkspace(personal.id, owner: owner(home)),
            .openFavorite(ProjectRef(kitchen.id, owner: owner(home)), workspace: garden.id),
        ] {
            window.run(.server(command))
        }
        #expect(ran.commands.isEmpty)
    }

    @Test("A window whose lists are not the open account's offers no servers")
    func staleWindow() {
        #expect(menu() != nil)
        #expect(menu(current: work) == nil)
        #expect(menu(owner: .demo) == nil)
        #expect(menu(owner: .fixtures) == nil)
    }

    @Test("Every server is listed with its workspaces, or by itself while none are known")
    func servers() throws {
        let before = try #require(menu())
        #expect(before.servers.map(\.id) == [home.id, work.id, club.id])
        #expect(before.servers.map(\.isCurrent) == [true, false, false])
        #expect(before.servers.map(\.needsSignIn) == [false, false, true])
        #expect(before.servers.map { $0.workspaces.map(\.id) } == [[personal.id, garden.id], [], []])
        #expect(before.servers.map(\.currentWorkspace) == [garden.id, nil, nil])
        #expect(before.allows(.switchServer(work.id)))
        #expect(before.allows(.switchServer(club.id)))
        // The open one is only marked.
        #expect(!before.allows(.switchServer(home.id)))

        directory.update(account: work, workspaces: [personal], counts: [:])
        let after = try #require(menu())
        #expect(after.servers.map { $0.workspaces.map(\.id) } == [[personal.id, garden.id], [personal.id], []])
        // Two servers can use the same workspace ID.
        #expect(after.allows(.openWorkspace(personal.id, owner: owner(home))))
        #expect(after.allows(.openWorkspace(personal.id, owner: owner(work))))
        #expect(!after.allows(.openWorkspace(garden.id, owner: owner(work))))
        #expect(!after.allows(.openWorkspace(personal.id, owner: owner(club))))
        #expect(!after.allows(.openWorkspace(personal.id, owner: .demo)))
    }

    @Test("A signed-out server and a removed favorite can't be opened from an older menu")
    func staleCommands() throws {
        favorites.toggle(account: work, project: kitchen, workspace: personal.id)
        let favorite = MacServerCommand.openFavorite(
            ProjectRef(kitchen.id, owner: owner(work)), workspace: personal.id)
        let current = try #require(menu())
        #expect(current.allows(favorite))
        #expect(current.allows(.switchServer(work.id)))

        let signedOut = try #require(menu([home, club]))
        #expect(!signedOut.allows(favorite))
        #expect(!signedOut.allows(.switchServer(work.id)))

        favorites.remove(ProjectRef(kitchen.id, owner: owner(work)))
        let removed = try #require(menu())
        #expect(!removed.allows(favorite))
    }

    @Test("While the account changes nothing here runs, and Combined Lists only where they can show")
    func busy() throws {
        favorites.toggle(account: work, project: kitchen, workspace: nil)
        let commands: [MacServerCommand] = [
            .showCombinedLists, .switchServer(work.id), .openWorkspace(personal.id, owner: owner(home)),
            .openFavorite(ProjectRef(kitchen.id, owner: owner(work)), workspace: nil),
        ]
        let ready = try #require(menu())
        let busy = try #require(menu(isBusy: true))
        for command in commands {
            #expect(ready.allows(command), "\(command)")
            #expect(!busy.allows(command), "\(command)")
        }
        let withoutLists = try #require(menu(offersCombinedLists: false))
        #expect(!withoutLists.allows(.showCombinedLists))
    }

    @Test("Favorites follow the sidebar's groups, order and hidden servers")
    func favoriteGroups() throws {
        #expect(menu()?.favorites.isEmpty == true)
        let shed = Project(id: "p2", name: "Shed")
        favorites.toggle(account: home, project: kitchen, workspace: garden.id)
        favorites.toggle(account: work, project: kitchen, workspace: personal.id)
        favorites.toggle(account: work, project: shed, workspace: personal.id)
        let homeKitchen = ProjectRef(kitchen.id, owner: owner(home))
        let workKitchen = ProjectRef(kitchen.id, owner: owner(work))
        let workShed = ProjectRef(shed.id, owner: owner(work))
        let outdoors = try #require(favorites.addGroup(named: "Outdoors"))
        favorites.addGroup(named: "Empty")
        favorites.setGroup(outdoors, for: workKitchen)
        // Folded in the sidebar, but a menu has nothing to unfold.
        favorites.toggleGroup(outdoors)

        let grouped = try #require(menu()).favorites
        #expect(grouped.map(\.name) == [nil, "Outdoors"])
        #expect(grouped.map { $0.rows.map(\.ref) } == [[homeKitchen, workShed], [workKitchen]])
        #expect(grouped.flatMap(\.rows).map(\.accountName) == ["home", "work", "work"])

        preferences.setGroupsFavorites(false)
        let flat = try #require(menu()).favorites
        #expect(flat.map { $0.rows.map(\.ref) } == [[homeKitchen, workKitchen, workShed]])

        preferences.setShowsFavorites(false, of: work.id)
        let shown = try #require(menu()).favorites
        #expect(shown.map { $0.rows.map(\.ref) } == [[homeKitchen]])
    }

    @Test("A command runs in its own window only, and not under a sheet")
    func windows() {
        let front = Ran()
        let back = Ran()
        let frontWindow = makeWindow(menu(), ran: front)
        let backWindow = makeWindow(menu(), ran: back)
        frontWindow.run(.server(.showCombinedLists))
        frontWindow.run(.server(.switchServer(work.id)))
        #expect(front.commands == [.server(.showCombinedLists), .server(.switchServer(work.id))])
        #expect(back.commands.isEmpty)

        // Combined Lists is open there now: a second one never opens.
        let covered = Ran()
        let coveredWindow = makeWindow(menu(), ran: covered, isCovered: true)
        coveredWindow.run(.server(.showCombinedLists))
        coveredWindow.run(.server(.switchServer(work.id)))
        #expect(covered.commands.isEmpty)

        // An account change closes the window's lists.
        backWindow.detach()
        backWindow.run(.server(.switchServer(work.id)))
        #expect(back.commands.isEmpty)
        #expect(backWindow.menu.servers == nil)
    }

    // MARK: Workspaces of the only server

    @Test("One server with several workspaces offers them, and nothing that needs several servers")
    func workspacesOfOneServer() throws {
        let shown = try #require(workspaceMenu())
        #expect(shown.workspaces == [personal, garden])
        #expect(shown.current == garden.id)
        #expect(shown.allows(personal.id, of: owner(home)))
        #expect(!shown.allows("shed", of: owner(home)))

        let ran = Ran()
        let window = makeWindow(menu([home]), workspaces: shown, ran: ran)
        #expect(window.menu.servers == nil)
        window.run(.server(.openWorkspace(personal.id, owner: owner(home))))
        window.run(.server(.showCombinedLists))
        #expect(ran.commands.isEmpty)
        window.run(.openWorkspace(personal.id, owner: owner(home)))
        #expect(ran.commands == [.openWorkspace(personal.id, owner: owner(home))])
    }

    @Test("Nothing to choose, or several servers: no Workspaces in the menu")
    func noWorkspaceMenu() {
        #expect(workspaceMenu(workspaces: [garden]) == nil)
        #expect(workspaceMenu(workspaces: []) == nil)
        // They are in Switch Server.
        #expect(workspaceMenu([home, work]) == nil)
        #expect(menu([home, work]) != nil)
    }

    @Test("The menu names no workspace of a locked account or of one that is not the open one")
    func foreignWorkspaces() throws {
        #expect(workspaceMenu(showsContent: false) == nil)
        #expect(workspaceMenu([work], open: work) == nil)
        #expect(workspaceMenu(owner: .demo) == nil)
        // Signed out, a window can still show the lists of the account that left.
        func signedOut(_ owner: RouteOwner) -> MacWorkspaceMenu? {
            MacWorkspaceMenu(
                accounts: [], open: nil, owner: owner, showsContent: true, workspaces: [personal, garden],
                current: garden.id, isBusy: false)
        }
        #expect(signedOut(owner(home)) == nil)
        #expect(signedOut(.demo) != nil)

        // Two servers can use the same workspace ID: a command of an older menu does nothing.
        let ran = Ran()
        let window = makeWindow(workspaces: workspaceMenu(), ran: ran)
        window.run(.openWorkspace(personal.id, owner: owner(work)))
        #expect(ran.commands.isEmpty)
    }

    @Test("Another workspace opens in its own window only, not under a sheet and not during an account change")
    func workspaceWindows() {
        let command = MacWindowCommand.openWorkspace(personal.id, owner: owner(home))
        let front = Ran()
        let back = Ran()
        let backWindow = makeWindow(workspaces: workspaceMenu(), ran: back)
        makeWindow(workspaces: workspaceMenu(), ran: front).run(command)
        #expect(front.commands == [command])
        makeWindow(workspaces: workspaceMenu(), ran: back, isCovered: true).run(command)
        makeWindow(workspaces: workspaceMenu(isBusy: true), ran: back).run(command)
        backWindow.detach()
        backWindow.run(command)
        #expect(back.commands.isEmpty)
        #expect(backWindow.menu.workspaces == nil)
    }

    /// The window's own lists and session, as the header reads them.
    @Test("The menu lists what the sidebar's header does, and follows a choice made there")
    func sameAsHeader() async throws {
        func fixture(_ names: [String]) async throws -> AppAccounts {
            let session = try SwitchingFixture.session(
                of: names.map {
                    .init($0, repository: FixtureRepository(projects: [], tasks: [], workspaces: [personal, garden]))
                })
            await session.waitUntilOpened()
            return AppAccounts.make(fixtures: session)
        }
        let accounts = try await fixture(["Home"])
        let lists = TaskLists(repository: accounts.repository, owner: .account(AccountID(rawValue: "Home")))
        let running = Task { await lists.workspaces.run() }
        defer { running.cancel() }
        func shown(_ accounts: AppAccounts) -> MacWorkspaceMenu? {
            MacWorkspaceMenu(accounts, navigation: ServerNavigation(), lists: lists)
        }
        #expect(shown(accounts) == nil)
        for _ in 0..<500 where !lists.workspaces.isVisible { try await Task.sleep(for: .milliseconds(10)) }
        let before = try #require(shown(accounts))
        #expect(before.workspaces == [personal, garden])
        #expect(before.current == lists.workspaces.currentWorkspace?.id)
        #expect(!before.isBusy)

        #expect(lists.workspaces.choose(garden.id))
        #expect(shown(accounts)?.current == garden.id)

        #expect(shown(try await fixture(["Home", "Work"])) == nil)
        #expect(shown(try await fixture(["Work"])) == nil, "Another account is open now")
    }

    // MARK: Favorites and titles

    @Test("Project › Add to Favorites runs through the window where the project can be a favorite")
    func projectFavorite() {
        var toggled = 0
        var offered = MacProjectCommands()
        #expect(!MacProjectMenu(offered).allows(.toggleFavorite))
        offered.isFavorite = true
        offered.toggleFavorite = { toggled += 1 }
        let shown = MacProjectMenu(offered)
        #expect(shown.allows(.toggleFavorite))
        #expect(shown.isFavorite)
        #expect(!shown.allows(.edit))

        let ran = Ran()
        let items = MacProjectCommands(menu: shown) { ran.commands.append(.project($0)) }
        #expect(items.isFavorite)
        items.toggleFavorite?()
        #expect(ran.commands == [.project(.toggleFavorite)])
        offered.run(.toggleFavorite)
        #expect(toggled == 1)
        let none = MacProjectCommands(menu: MacProjectMenu()) { _ in }
        #expect(none.toggleFavorite == nil)
    }

    @Test("Every row names its server, the untouched default workspace translated")
    func titles() {
        #expect(WorkspaceText.title(of: garden, on: "Home") == "Home · Garden")
        let untouched = Workspace(id: "w", name: "Personal", isDefault: true)
        #expect(
            WorkspaceText.title(of: untouched, on: "Home")
                == "Home · " + String(localized: "Personal", table: "Workspaces"))
    }
}
#endif
