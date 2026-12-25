import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The other signed-in servers, where the window can't show the open one: at the sign-in and
/// while an encrypted account is locked. Everywhere else the account menu and the Mac sidebar's
/// header list them.
///
/// The regular account session has one active server. Offline edits stay in the previous
/// account's store until that account syncs, for example when it is selected again (issue #60).
struct ServerSwitcher: View {
    @Environment(\.serverAccounts) private var accounts

    var body: some View {
        if let accounts, let session = accounts.session,
            session.enrolledAccounts.count > (session.account == nil ? 0 : 1)
        {
            Menu {
                ServerSwitcherMenuItems(workspaces: nil)
            } label: {
                Label {
                    Text("Switch Server", tableName: "Servers")
                } icon: {
                    Image(systemName: "server.rack")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(session.isInTransition || session.isChangingServer || session.gate.isRenewingSignIn)
            .accessibilityHint(ServerText.scope)
            .accessibilityIdentifier("server-switcher")
        }
    }
}

/// What a menu lists to change the workspace or the server: the open server's workspaces, then
/// the other servers. Each platform puts it into a menu of its own and adds what else belongs
/// there. A server that does not open says so at the window (``ServerNavigation``).
///
/// The other servers' workspaces and counts are what this device last knew of them. A server it
/// knows nothing about is listed by its name.
struct ServerSwitcherMenuItems: View {
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let workspaces: WorkspaceSwitcherModel?
    /// What to list; `nil` reads it here, and again with every change.
    var content: ServerSwitcherContent?
    /// The screen's text size, where the menu's own is another one. Not from the environment: a
    /// value set there makes iOS start an open menu over with every update of the screen.
    var textSize: DynamicTypeSize?
    var onWorkspaceChange: () -> Void = {}

    /// From this many servers on, each other one takes one row, so the menu stays short.
    static let groupsServersFrom = 4

    var body: some View {
        ServerSwitcherRows(
            content: content ?? ServerSwitcherContent(accounts: accounts, workspaces: workspaces),
            namesServers: (textSize ?? typeSize).isAccessibilitySize || voiceOver,
            workspaces: workspaces, onWorkspaceChange: onWorkspaceChange)
    }
}

/// What ``ServerSwitcherMenuItems`` lists, as a value.
struct ServerSwitcherContent: Equatable {
    typealias Counts = [WorkspaceRef: WorkspaceCounts]

    struct Row: Equatable, Identifiable {
        let workspace: Workspace
        var counts: WorkspaceCounts
        var id: WorkspaceID { workspace.id }
    }

    struct Server: Equatable, Identifiable {
        let account: StoredAccount
        /// Its name on this device.
        let name: String
        /// Its workspaces, as last known. Empty where the server itself is the only choice.
        var rows: [Row]
        var id: StoredAccount.ID { account.id }
        var owner: RouteOwner { .account(account.id) }
    }

    /// The open server, without its workspaces; `nil` without an account.
    private(set) var open: Server?
    /// The open server's workspaces, or the only ones there are. Empty without a choice.
    private(set) var workspaces: [Row] = []
    /// The workspace the lists show.
    private(set) var current: WorkspaceID?
    private(set) var others: [Server] = []

    /// Whether there is another server, or was one before the sign-in.
    var hasSeveralServers: Bool { serverCount > 1 }
    var serverCount: Int { others.count + (open == nil ? 0 : 1) }

    /// The open workspaces belong to the account, or to the fixture or demo data without one.
    private var owner: RouteOwner { open?.owner ?? .fixtures }

    /// Every row's counts.
    var counts: Counts {
        var counts = Counts()
        for row in workspaces { counts[WorkspaceRef(row.id, owner: owner)] = row.counts }
        for server in others {
            for row in server.rows { counts[WorkspaceRef(row.id, owner: server.owner)] = row.counts }
        }
        return counts
    }

    /// The same rows with these counts. A row without one keeps its own.
    func showing(_ counts: Counts) -> Self {
        func replaced(_ rows: [Row], of owner: RouteOwner) -> [Row] {
            rows.map { Row(workspace: $0.workspace, counts: counts[WorkspaceRef($0.id, owner: owner)] ?? $0.counts) }
        }
        var content = self
        content.workspaces = replaced(workspaces, of: owner)
        content.others = others.map { Server(account: $0.account, name: $0.name, rows: replaced($0.rows, of: $0.owner)) }
        return content
    }
}

extension ServerSwitcherContent {
    /// What there is to choose now.
    @MainActor
    init(accounts: AppAccounts?, workspaces model: WorkspaceSwitcherModel?) {
        self.init()
        let session = accounts?.session
        let servers = session?.enrolledAccounts ?? []
        open = session?.account.map { Self.server($0, rows: []) }
        others = servers.filter { $0.id != open?.id }.map { account in
            // Only where the menu names workspaces: the sign-in has none to go to.
            let rows = model == nil || account.status != .active ? nil : accounts?.workspaceDirectory.rows(for: account)
            return Self.server(account, rows: (rows ?? []).map { Row(workspace: $0.workspace, counts: $0.counts) })
        }
        guard let model, servers.count > 1 || model.isVisible else { return }
        current = model.scopeID
        workspaces = model.workspaces.map { Row(workspace: $0, counts: model.pickerCounts(for: $0.id)) }
    }

    @MainActor
    private static func server(_ account: StoredAccount, rows: [Row]) -> Server {
        Server(account: account, name: ServerFavorites.shared.displayName(for: account), rows: rows)
    }
}

/// The rows of ``ServerSwitcherMenuItems``.
private struct ServerSwitcherRows: View {
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation
    let content: ServerSwitcherContent
    /// A menu section header can scroll out of sight or be skipped when moving by button.
    let namesServers: Bool
    let workspaces: WorkspaceSwitcherModel?
    let onWorkspaceChange: () -> Void

    var body: some View {
        let open = content.hasSeveralServers ? content.open : nil
        if !content.workspaces.isEmpty {
            Section {
                ForEach(content.workspaces) { row in
                    openWorkspaceButton(row, on: open)
                }
            } header: {
                if let open {
                    Text(verbatim: open.name)
                } else {
                    Text("Workspaces", tableName: "Servers")
                }
            }
        } else if let open {
            serverButton(open, selected: true)
        }
        if let accounts, let current = content.open?.account, current.status != .active {
            Button {
                navigation?.switchServer(to: current.id, accounts: accounts)
            } label: {
                Label {
                    ServerText.signInAgain
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
            }
            .accessibilityIdentifier("server-sign-in")
        }
        if content.serverCount >= ServerSwitcherMenuItems.groupsServersFrom {
            Section {
                ForEach(content.others) { server in
                    compactRow(server)
                }
            } header: {
                Text(verbatim: lastKnown(String(localized: "Other Servers", table: "Servers")))
            }
        } else {
            ForEach(content.others) { server in
                if server.rows.isEmpty {
                    serverButton(server, selected: false)
                } else {
                    Section {
                        workspaceButtons(server)
                    } header: {
                        Text(verbatim: lastKnown(server.name))
                    }
                }
            }
        }
    }

    /// One of many servers: its only workspace, or a submenu with them.
    @ViewBuilder private func compactRow(_ server: ServerSwitcherContent.Server) -> some View {
        if server.rows.isEmpty {
            serverButton(server, selected: false)
        } else if server.rows.count == 1, let row = server.rows.first {
            Button {
                open(row, on: server)
            } label: {
                Text(verbatim: server.name)
                WorkspaceText.counts(row.counts)
            }
            .accessibilityIdentifier("server-workspace-\(server.id.rawValue)-\(row.id.rawValue)")
        } else {
            Menu {
                workspaceButtons(server)
            } label: {
                Text(verbatim: server.name)
            }
            .accessibilityIdentifier("server-choice-\(server.id.rawValue)")
        }
    }

    private func openWorkspaceButton(
        _ row: ServerSwitcherContent.Row, on server: ServerSwitcherContent.Server?
    ) -> some View {
        let selected = content.current == row.id
        return Button {
            choose(row.id)
        } label: {
            if selected {
                Label {
                    name(of: row.workspace, on: server, isOpen: true)
                } icon: {
                    Image(systemName: "checkmark")
                }
            } else {
                name(of: row.workspace, on: server, isOpen: true)
            }
            WorkspaceText.counts(row.counts)
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("workspace-\(row.id.rawValue)")
    }

    private func workspaceButtons(_ server: ServerSwitcherContent.Server) -> some View {
        ForEach(server.rows) { row in
            Button {
                open(row, on: server)
            } label: {
                name(of: row.workspace, on: server, isOpen: false)
                WorkspaceText.counts(row.counts)
            }
            .accessibilityIdentifier("server-workspace-\(server.id.rawValue)-\(row.id.rawValue)")
        }
    }

    /// Nothing happens when these are no longer the open account's workspaces: a menu can be older
    /// than a switch in another window. The model knows whether the workspace is still there.
    private func choose(_ workspace: WorkspaceID) {
        guard let workspaces, accounts.map({ workspaces.switches($0.repository) }) ?? true else { return }
        if workspaces.choose(workspace) { onWorkspaceChange() }
    }

    /// ``ServerNavigation`` checks the account now, and the workspace once the server is open.
    private func open(_ row: ServerSwitcherContent.Row, on server: ServerSwitcherContent.Server) {
        guard let accounts else { return }
        navigation?.open(.init(workspace: row.id, owner: server.owner), accounts: accounts)
    }

    private func name(of workspace: Workspace, on server: ServerSwitcherContent.Server?, isOpen: Bool) -> Text {
        guard let server, namesServers else { return WorkspaceText.name(of: workspace) }
        let row = WorkspaceText.title(of: workspace, on: server.name)
        return Text(verbatim: isOpen ? row : lastKnown(row))
    }

    private func lastKnown(_ title: String) -> String {
        title + " · " + String(localized: "Last known counts", table: "Servers")
    }

    private func serverButton(_ server: ServerSwitcherContent.Server, selected: Bool) -> some View {
        let needsSignIn = server.account.status != .active
        return Button {
            if let accounts { navigation?.switchServer(to: server.id, accounts: accounts) }
        } label: {
            Label {
                Text(verbatim: server.name)
            } icon: {
                Image(
                    systemName: selected
                        ? "checkmark" : needsSignIn ? "exclamationmark.triangle.fill" : "server.rack")
            }
            if needsSignIn {
                ServerText.signInAgain
            } else {
                Text(verbatim: server.account.account.server.displayName)
            }
        }
        .accessibilityIdentifier("server-choice-\(server.id.rawValue)")
        .disabled(selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Adding a project to the favorites or removing it: the sidebar's context menu and the Mac's
/// Project menu. `nil` with one server, for an account without favorites, and in a window
/// that does not show the open account.
@MainActor
struct ProjectPin {
    private let session: AccountSession
    private let account: StoredAccount
    private let project: Project
    private let workspace: WorkspaceID?

    init?(_ project: Project, workspace: WorkspaceID?, owner: RouteOwner, accounts: AppAccounts?) {
        guard let session = accounts?.session, let current = session.account, session.enrolledAccounts.count > 1,
            owner == .account(current.id), ServerFavorites.shared.allowsFavorites(current),
            session.contentExposure == .allowed
        else { return nil }
        self.session = session
        account = current
        self.project = project
        self.workspace = workspace
    }

    var isPinned: Bool { ServerFavorites.shared.isFavorite(account: account, project: project.id) }

    /// Does nothing once another account is open.
    func toggle() {
        guard session.account?.id == account.id else { return }
        ServerFavorites.shared.toggle(account: account, project: project, workspace: workspace)
    }
}

struct ProjectPinButton: View {
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.routeOwner) private var owner
    let project: Project
    let workspace: WorkspaceID?

    var body: some View {
        if let pin = ProjectPin(project, workspace: workspace, owner: owner, accounts: accounts) {
            let isPinned = pin.isPinned
            Button {
                pin.toggle()
            } label: {
                Label {
                    Text(isPinned ? ServerFavoritesText.remove : ServerFavoritesText.add)
                } icon: {
                    Image(systemName: isPinned ? "star.slash" : "star")
                }
            }
        }
    }
}
