#if os(macOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The View menu's commands for several signed-in servers (issues #57 and #61): what the top
/// of the sidebar offers, so that a hidden sidebar takes none of it away.
enum MacServerCommand: Hashable {
    /// Switch Server: a workspace of the open server, or the Inbox of another server's.
    case openWorkspace(WorkspaceID, owner: RouteOwner)
    /// Switch Server: a server whose workspaces this device does not know, or that needs a
    /// new sign-in.
    case switchServer(StoredAccount.ID)
    case showCombinedLists
    case openFavorite(ProjectRef, workspace: WorkspaceID?)
}

/// What the View menu shows of the signed-in servers. A value like ``MacWindowMenu``: the
/// window works it out again when a command runs, so a menu that is older than the accounts
/// does nothing.
struct MacServerMenu: Equatable {
    struct Server: Equatable, Identifiable {
        let id: StoredAccount.ID
        let name: String
        let isCurrent: Bool
        let needsSignIn: Bool
        /// As last known; empty where the server itself is the only choice.
        let workspaces: [Workspace]
        /// The workspace the lists show; `nil` for a server that is not open.
        let currentWorkspace: WorkspaceID?

        var owner: RouteOwner { .account(id) }
    }

    /// The favorites of one group, or those without a group.
    struct FavoriteGroup: Equatable, Identifiable {
        let id: UUID?
        let name: String?
        let rows: [ServerFavorites.Row]
    }

    let servers: [Server]
    /// As the sidebar shows them (``SidebarPreferences``), but never folded, and without the
    /// groups that are empty.
    let favorites: [FavoriteGroup]
    let offersCombinedLists: Bool
    /// The account is changing or signing in again: everything here is dimmed.
    let isBusy: Bool

    /// `nil` with fewer than two servers, so the menus of a single account stay as they are,
    /// and in a window whose lists (`owner`) are not the open account's.
    ///
    /// - Parameters:
    ///   - workspaces: The open account's workspaces, from the window's lists.
    ///   - directory: The other accounts' workspaces.
    @MainActor
    init?(
        accounts: [StoredAccount], current: StoredAccount.ID?, owner: RouteOwner,
        workspaces: [Workspace], currentWorkspace: WorkspaceID?, directory: ServerWorkspaceDirectory,
        favorites: ServerFavorites = .shared, preferences: SidebarPreferences = .shared,
        offersCombinedLists: Bool, isBusy: Bool
    ) {
        guard SidebarPreferences.hasSeveralServers(accounts), let current, owner == .account(current) else {
            return nil
        }
        servers = accounts.map { account in
            let isCurrent = account.id == current
            return Server(
                id: account.id, name: favorites.displayName(for: account), isCurrent: isCurrent,
                needsSignIn: account.status != .active,
                workspaces: isCurrent ? workspaces : directory.rows(for: account).map(\.workspace),
                currentWorkspace: isCurrent ? currentWorkspace : nil)
        }
        let rows = favorites.rows(for: preferences.favoriteAccounts(in: accounts))
        var groups = [FavoriteGroup(id: nil, name: nil, rows: rows)]
        if preferences.groupsFavorites(for: accounts) {
            groups = [FavoriteGroup(id: nil, name: nil, rows: rows.filter { $0.groupID == nil })]
            groups += favorites.groups.map { group in
                FavoriteGroup(id: group.id, name: group.name, rows: rows.filter { $0.groupID == group.id })
            }
        }
        self.favorites = groups.filter { !$0.rows.isEmpty }
        self.offersCombinedLists = offersCombinedLists
        self.isBusy = isBusy
    }

    /// The menu of a window that shows `lists`.
    @MainActor
    init?(_ accounts: AppAccounts?, lists: TaskLists) {
        guard let accounts, let session = accounts.session, session.enrolledAccounts.count > 1 else { return nil }
        self.init(
            accounts: session.enrolledAccounts, current: session.account?.id, owner: lists.owner,
            workspaces: lists.workspaces.workspaces, currentWorkspace: lists.workspaces.scopeID,
            directory: accounts.workspaceDirectory, offersCombinedLists: session.canShowCombinedLists,
            // Not `isInTransition`: its end is not observed, so the menu could stay dimmed.
            // ``ServerNavigation`` asks for it when a command runs.
            isBusy: session.isChangingServer || session.gate.isRenewingSignIn)
    }

    /// Whether the menu lists `command` and it can run now.
    func allows(_ command: MacServerCommand) -> Bool {
        guard !isBusy else { return false }
        switch command {
        case let .openWorkspace(id, owner):
            return servers.contains { server in
                server.owner == owner && server.workspaces.contains { $0.id == id }
            }
        case let .switchServer(id):
            return servers.contains { $0.id == id && !$0.isCurrent }
        case .showCombinedLists:
            return offersCombinedLists
        case let .openFavorite(ref, workspace):
            return favorites.contains { group in
                group.rows.contains { $0.ref == ref && $0.workspace == workspace }
            }
        }
    }
}

/// View › Workspaces: the open server's workspaces while it is the only one, so that a hidden
/// sidebar doesn't keep its header's choice away. With several servers they are in Switch
/// Server (``MacServerMenu``), and nothing about servers appears here.
struct MacWorkspaceMenu: Equatable {
    /// Whose workspaces these are.
    let owner: RouteOwner
    let workspaces: [Workspace]
    /// The workspace the lists show.
    let current: WorkspaceID
    /// The account is changing or signing in again: the menu is dimmed, as the header is.
    let isBusy: Bool

    /// `nil` where the header offers no workspaces either: with only one, or none. Also in a
    /// window whose lists (`owner`) are not the open account's, or not its demo or fixture data
    /// without one, and while the account is locked, so the menu never names another account's
    /// workspaces.
    ///
    /// - Parameters:
    ///   - open: The open account; `nil` without one.
    ///   - showsContent: The open account isn't locked.
    @MainActor
    init?(
        accounts: [StoredAccount], open: StoredAccount.ID?, owner: RouteOwner, showsContent: Bool,
        workspaces: [Workspace], current: WorkspaceID?, isBusy: Bool
    ) {
        guard !SidebarPreferences.hasSeveralServers(accounts), showsContent, workspaces.count > 1,
            let current, workspaces.contains(where: { $0.id == current })
        else { return nil }
        if let open {
            guard owner == .account(open) else { return nil }
        } else if case .account = owner {
            return nil
        }
        self.owner = owner
        self.workspaces = workspaces
        self.current = current
        self.isBusy = isBusy
    }

    /// The menu of a window that shows `lists`.
    @MainActor
    init?(_ accounts: AppAccounts?, navigation: ServerNavigation?, lists: TaskLists) {
        let session = accounts?.session
        self.init(
            accounts: session?.enrolledAccounts ?? [], open: session?.account?.id, owner: lists.owner,
            showsContent: session.map { $0.contentExposure.showsAccountContent(at: $0.encryptedSessionStatus) } ?? true,
            workspaces: lists.workspaces.workspaces, current: lists.workspaces.current,
            isBusy: MacSidebarHeader.isBusy(accounts, navigation))
    }

    /// Whether the menu lists `workspace` of `owner` and it can be chosen now.
    func allows(_ workspace: WorkspaceID, of owner: RouteOwner) -> Bool {
        !isBusy && owner == self.owner && workspaces.contains { $0.id == workspace }
    }
}

/// View › Workspaces of the key window, with a check mark on the one its lists show.
struct MacWorkspaceMenuItems: View {
    let menu: MacWorkspaceMenu
    let window: MacWindowCommands

    var body: some View {
        Menu {
            Section {
                ForEach(menu.workspaces) { workspace in
                    let command = MacWindowCommand.openWorkspace(workspace.id, owner: menu.owner)
                    Toggle(
                        isOn: Binding {
                            workspace.id == menu.current
                        } set: { _ in
                            window.run(command)
                        }
                    ) {
                        WorkspaceText.name(of: workspace)
                    }
                    .disabled(!window.menu.allows(command))
                }
            }
            Section { WorkspaceText.managedInWebApp }
        } label: {
            Text("Workspaces", tableName: "Servers")
        }
        .disabled(menu.isBusy || window.menu.isCovered)
    }
}

/// View › Switch Server, Combined Lists and Favorites of the key window. Every row names its
/// server, because VoiceOver can skip a section's header.
struct MacServerMenuItems: View {
    let menu: MacServerMenu
    let window: MacWindowCommands

    var body: some View {
        Menu {
            ForEach(menu.servers) { server in
                Section {
                    choices(of: server)
                }
            }
        } label: {
            Text("Switch Server", tableName: "Servers")
        }
        .disabled(menu.isBusy || window.menu.isCovered)

        Button {
            window.run(.server(.showCombinedLists))
        } label: {
            Text("Combined Lists", tableName: "Servers")
        }
        .disabled(!window.menu.allows(.server(.showCombinedLists)))

        Menu {
            ForEach(menu.favorites) { group in
                if let name = group.name {
                    Section {
                        favorites(group.rows)
                    } header: {
                        Text(verbatim: name)
                    }
                } else {
                    Section {
                        favorites(group.rows)
                    }
                }
            }
        } label: {
            Text(ServerFavoritesText.favorites)
        }
        .disabled(menu.favorites.isEmpty || menu.isBusy || window.menu.isCovered)
    }

    @ViewBuilder
    private func choices(of server: MacServerMenu.Server) -> some View {
        if server.workspaces.isEmpty {
            choice(.switchServer(server.id), name(of: server), isOn: server.isCurrent)
        } else {
            ForEach(server.workspaces) { workspace in
                choice(
                    .openWorkspace(workspace.id, owner: server.owner),
                    WorkspaceText.title(of: workspace, on: server.name),
                    isOn: workspace.id == server.currentWorkspace)
            }
        }
    }

    private func name(of server: MacServerMenu.Server) -> String {
        guard server.needsSignIn else { return server.name }
        return server.name + " · " + String(localized: "Sign In Again", table: "Servers")
    }

    /// A check mark on the open server's workspace.
    private func choice(_ command: MacServerCommand, _ title: String, isOn: Bool) -> some View {
        Toggle(
            isOn: Binding {
                isOn
            } set: { _ in
                window.run(.server(command))
            }
        ) {
            Text(verbatim: title)
        }
        .disabled(!window.menu.allows(.server(command)))
    }

    private func favorites(_ rows: [ServerFavorites.Row]) -> some View {
        ForEach(rows) { row in
            let command = MacWindowCommand.server(.openFavorite(row.ref, workspace: row.workspace))
            Button {
                window.run(command)
            } label: {
                Text(verbatim: StructureNamePresentation.text(.project, row.name) + " · " + row.accountName)
            }
            .disabled(!window.menu.allows(command))
        }
    }
}
#endif
