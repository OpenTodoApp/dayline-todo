import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The regular account session has one active server. Offline edits stay in the previous
/// account's store until that account syncs, for example when it is selected again (issue #60).
struct ServerSwitcher: View {
    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var problem: ServerSwitchProblem?
    var includesCurrent = true
    var workspaces: WorkspaceSwitcherModel?
    var onWorkspaceChange: () -> Void = {}

    var body: some View {
        if let accounts, let session = accounts.session,
            session.enrolledAccounts.count > (session.account == nil ? 0 : 1)
        {
            Menu {
                if let workspaces, let current = session.account, !workspaces.workspaces.isEmpty {
                    Section {
                        ForEach(workspaces.workspaces) { workspace in
                            Button {
                                if workspaces.choose(workspace.id) { onWorkspaceChange() }
                            } label: {
                                if workspaces.scopeID == workspace.id {
                                    Label {
                                        workspaceName(workspace, on: current)
                                    } icon: {
                                        Image(systemName: "checkmark")
                                    }
                                } else {
                                    workspaceName(workspace, on: current)
                                }
                                WorkspaceText.counts(workspaces.pickerCounts(for: workspace.id))
                            }
                            .accessibilityAddTraits(workspaces.scopeID == workspace.id ? .isSelected : [])
                            .accessibilityIdentifier("workspace-\(workspace.id.rawValue)")
                        }
                    } header: {
                        Text(verbatim: ServerFavorites.shared.displayName(for: current))
                    }
                }
                ForEach(session.enrolledAccounts) { server in
                    let selected = session.account?.id == server.id
                    let rows = accounts.workspaceDirectory.rows(for: server)
                    if !selected, server.status == .active, workspaces != nil, let navigation, !rows.isEmpty {
                        Section {
                            ForEach(rows) { row in
                                Button {
                                    let request = ServerNavigation.Request(
                                        workspace: row.id, owner: .account(server.id))
                                    navigation.open(request, accounts: accounts)
                                } label: {
                                    workspaceName(row.workspace, on: server)
                                    WorkspaceText.counts(row.counts)
                                }
                                .accessibilityIdentifier("server-workspace-\(server.id.rawValue)-\(row.id.rawValue)")
                            }
                        } header: {
                            let name = ServerFavorites.shared.displayName(for: server)
                            let detail = String(localized: "Last known counts", table: "Servers")
                            Text(verbatim: name + " · " + detail)
                        }
                    } else if !selected || (workspaces?.workspaces.isEmpty ?? true) {
                        serverButton(server, selected: selected, session: session)
                    }
                }
            } label: {
                Label {
                    if includesCurrent, let current = session.account {
                        VStack(alignment: .leading) {
                            Text(verbatim: ServerFavorites.shared.displayName(for: current))
                            if let workspace = workspaces?.currentWorkspace {
                                WorkspaceText.name(of: workspace).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Switch Server", tableName: "Servers")
                    }
                } icon: {
                    Image(systemName: "server.rack")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .disabled(session.isInTransition || session.isChangingServer || session.gate.isRenewingSignIn)
            .accessibilityHint(
                Text(
                    "Switching changes all windows. Dayline can also sync your other servers and, with reminders on, show their timed reminders.",
                    tableName: "Servers")
            )
            .accessibilityIdentifier("server-switcher")
            .alert(
                (problem ?? .unavailable).message,
                isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })
            ) {}
        }
    }

    /// A menu section header can scroll out of sight or be skipped when moving by button.
    private func workspaceName(_ workspace: Workspace, on server: StoredAccount) -> Text {
        guard typeSize.isAccessibilitySize || voiceOver else { return WorkspaceText.name(of: workspace) }
        let row = WorkspaceText.title(of: workspace, on: ServerFavorites.shared.displayName(for: server))
        if accounts?.session?.account?.id == server.id { return Text(verbatim: row) }
        return Text(verbatim: row + " · " + String(localized: "Last known counts", table: "Servers"))
    }

    private func serverButton(_ server: StoredAccount, selected: Bool, session: AccountSession) -> some View {
        Button {
            Task {
                do throws(ServerChangeError) {
                    try await session.switchServer(to: server.id)
                } catch { problem = ServerSwitchProblem(error) }
            }
        } label: {
            Label {
                Text(verbatim: ServerFavorites.shared.displayName(for: server))
            } icon: {
                Image(systemName: selected ? "checkmark" : "server.rack")
            }
            if server.status != .active {
                Text("Sign In Again", tableName: "Servers")
            } else {
                Text(verbatim: server.account.server.displayName)
            }
        }
        .accessibilityIdentifier("server-choice-\(server.id.rawValue)")
        .disabled(selected)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct ServerSettings: View {
    @Environment(\.serverAccounts) private var accounts
    @State private var login: Login?
    @State private var rename: StoredAccount?
    @State private var name = ""
    @State private var failed = false

    private struct Login: Identifiable {
        let id = UUID()
        let model: SignInModel
    }

    var body: some View {
        if let accounts, let session = accounts.session, let current = session.account {
            Section {
                ServerSwitcher()
                if session.enrolledAccounts.count > 1 {
                    Button {
                        name = ServerFavorites.shared.localName(for: current) ?? ""
                        rename = current
                    } label: {
                        Text("Rename Locally…", tableName: "Servers")
                    }
                    .alert(
                        Text("Rename Locally…", tableName: "Servers"),
                        isPresented: Binding(get: { rename != nil }, set: { if !$0 { rename = nil } }),
                        presenting: rename
                    ) { server in
                        TextField(text: $name) { Text("Server Name", tableName: "Servers") }
                        Button(role: .cancel) {
                        } label: {
                            Text("Cancel", tableName: "SignIn")
                        }
                        Button {
                            if session.account?.id == server.id { ServerFavorites.shared.rename(server, to: name) }
                        } label: {
                            Text("Save", tableName: "Servers")
                        }
                    }
                }
                // A Section can install a presenter on every row in the Form, which
                // closes Settings when several rows try to show the same sign-in.
                // Keep its single presenter alive while the account is changing.
                if session.canAddServer || login != nil || failed {
                    Button {
                        let model = session.makeServerSignInModel { result in
                            login = nil
                            if case .failure = result { failed = true }
                        }
                        login = Login(model: model)
                    } label: {
                        Label {
                            Text("Add Server…", tableName: "Servers")
                        } icon: {
                            Image(systemName: "plus")
                        }
                    }
                    .accessibilityIdentifier("settings-add-server")
                    .sheet(item: $login) { flow in
                        SignInFlowView(
                            model: flow.model,
                            onCancel: {
                                accounts.accessLogin?.finish(.cancelled)
                                accounts.browserLogin?.cancel()
                                login = nil
                            }
                        )
                        .environment(session.gate)
                        .environment(accounts.browserLogin)
                        .accessLoginSheet(accounts.accessLogin)
                    }
                    .alert(
                        Text("Couldn’t add this server. Check your drafts and server address.", tableName: "Servers"),
                        isPresented: $failed
                    ) {}
                }
            } header: {
                Text("Servers", tableName: "Servers")
            } footer: {
                Text(
                    "Switching changes all windows. Dayline can also sync your other servers and, with reminders on, show their timed reminders.",
                    tableName: "Servers")
            }
            .disabled(session.isInTransition || session.isChangingServer || session.gate.isRenewingSignIn)
        }
    }
}

struct ServerSidebar: View {
    let workspaces: WorkspaceSwitcherModel
    @Binding var combinedLists: Bool
    var onWorkspaceChange: () -> Void = {}
    #if os(iOS)
    /// Updates of the list leave the switcher's open menu alone (``SteadyMenuRow``).
    var keepsOpenMenu = false
    #endif

    @Environment(\.serverAccounts) private var accounts
    @Environment(\.serverNavigation) private var navigation

    var body: some View {
        if let accounts, let session = accounts.session, session.enrolledAccounts.count > 1 {
            switcher.selectionDisabled()
            CombinedListsButton(presentation: $combinedLists).selectionDisabled()
            ServerFavoritesSection(accounts: session.enrolledAccounts) { ref, workspace in
                navigation?.open(.init(project: ref, workspace: workspace), accounts: accounts)
            }
            SidebarEditButton(accounts: session.enrolledAccounts).selectionDisabled()
        } else if workspaces.isVisible {
            WorkspaceSwitcher(model: workspaces, onChange: onWorkspaceChange).selectionDisabled()
        }
    }

    @ViewBuilder
    private var switcher: some View {
        let switcher = ServerSwitcher(workspaces: workspaces, onWorkspaceChange: onWorkspaceChange)
        #if os(iOS)
        if keepsOpenMenu { SteadyMenuRow { switcher } } else { switcher }
        #else
        switcher
        #endif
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
