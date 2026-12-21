import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// A separate view tree. Nothing registered with App Intents, widgets, Watch or
/// reminders follows a Labs repository. Opening the sheet does not connect to a
/// real server until the tester explicitly chooses the connected mode.
struct MultiServerLabView: View {
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var coordinator: AccountCoordinator?
    @State private var sidebar: LabSidebarModel?
    @State private var service: LiveSignInService?
    @State private var access = AccessLoginController()
    @State private var actions = LabTaskActions()
    @State private var closing = false
    @State private var problem: LabProblem?
    @State private var loginProblem: LabProblem?
    @State private var login: LabLogin?
    @State private var renaming: AccountCoordinator.Server?
    @State private var localName = ""
    @State private var removal: AccountCoordinator.Server?
    @State private var destination: LabDestination?
    @MainActor private static var inUse = false

    var body: some View {
        NavigationStack {
            List {
                if let coordinator, let sidebar {
                    if !coordinator.browsableServers.isEmpty {
                        if WorkspaceSwitcherModel.showsPicker(for: coordinator.browsableServers) {
                            LabServerPicker(coordinator: coordinator, sidebar: sidebar) { choice in
                                switchWorkspace(choice, in: coordinator)
                            }
                        }
                        standardLists(sidebar.layout)
                        LabSidebar(
                            sources: coordinator.browsableServers.map {
                                LabProjectSource(
                                    owner: $0.id, name: sidebar.layout.displayName($0), projects: $0.projects,
                                    workspaces: $0.workspaces, isOffline: $0.status.isOffline)
                            },
                            model: sidebar,
                            onOpen: { ref in
                                do {
                                    try coordinator.selectSidebarProject(ref)
                                    destination = .project(ref)
                                } catch { problem = LabProblem(error) }
                            })
                    }
                    servers(coordinator, sidebar: sidebar)
                    Section {
                        Button {
                            Task { await stop() }
                        } label: {
                            lab("Change test mode")
                        }
                    }
                } else {
                    Section {
                        Button {
                            start(samples: true)
                        } label: {
                            Label {
                                lab("Try two sample servers")
                            } icon: {
                                Image(systemName: "square.stack.3d.up")
                            }
                        }
                        Button {
                            start(samples: false)
                        } label: {
                            Label {
                                lab("Connect test servers")
                            } icon: {
                                Image(systemName: "network")
                            }
                        }
                    } footer: {
                        lab(
                            "Edit sample tasks in memory or browse connected servers read-only. Your everyday account, widgets and Watch stay unchanged."
                        )
                    }
                }
            }
            .disabled(closing || coordinator?.busy == true)
            .navigationTitle(lab("Multi-server test"))
            .navigationDestination(item: $destination) { route in
                if let coordinator, let sidebar {
                    LabTasks(coordinator: coordinator, sidebar: sidebar, route: route, actions: actions) { choice in
                        switchWorkspace(choice, in: coordinator)
                    }
                    .id(route)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { doneButton }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { doneButton }
                if let coordinator, service != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            Task { await coordinator.refresh() }
                        } label: {
                            Label {
                                lab("Refresh")
                            } icon: {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(coordinator.busy)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, idealWidth: 620, minHeight: 470, idealHeight: 600)
        #endif
        .onChange(of: phase) { _, value in
            coordinator?.setActive(value == .active && LabsAccessGate.shared.isMultiServerLabAvailable)
        }
        .onDisappear {
            access.finish(.cancelled)
            login = nil
            coordinator?.setActive(false)
            Task { await stop() }
        }
        .sheet(
            item: $login,
            onDismiss: {
                if let loginProblem {
                    problem = loginProblem
                    self.loginProblem = nil
                }
            }
        ) { flow in
            SignInFlowView(model: flow.model, onCancel: { login = nil })
                .accessLoginSheet(access)
        }
        .alert(
            lab("Rename Locally…"),
            isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
            presenting: renaming
        ) { server in
            TextField(text: $localName) { lab("Server Name") }
            Button(role: .cancel) {
            } label: {
                LabSidebarText.cancel
            }
            Button {
                guard coordinator?.servers.contains(where: { $0 === server }) == true else { return }
                sidebar?.update { $0.renameServer(server.id, to: localName) }
            } label: {
                LabSidebarText.save
            }
        } message: { _ in
            lab("Leave the name blank to use the server address.")
        }
        .alert(item: $problem) { error in
            Alert(title: lab("Multi-server test"), message: error.message, dismissButton: .default(lab("OK")))
        }
        .confirmationDialog(
            lab("Remove this server from Labs?"),
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            presenting: removal
        ) { server in
            Button(role: .destructive) {
                Task {
                    guard let coordinator, let sidebar else { return }
                    do {
                        try await coordinator.remove(server.id)
                    } catch { problem = LabProblem(error) }
                    // Removal may finish locally even if credential cleanup reports an error.
                    if !coordinator.servers.contains(where: { $0.id == server.id }) {
                        sidebar.update { $0.forget(server.id) }
                        actions.forget(server.id)
                    }
                }
            } label: {
                lab("Remove from Labs")
            }
        } message: { server in
            Text(verbatim: server.name)
            lab("Only the local Labs copy and its credentials will be removed.")
        }
    }

    private func switchWorkspace(_ choice: Routed<WorkspaceID?>, in coordinator: AccountCoordinator) {
        do {
            try coordinator.selectFromPicker(choice)
            destination = nil
        } catch { problem = LabProblem(error) }
    }

    private var doneButton: some View {
        Button {
            dismiss()
        } label: {
            lab("Done")
        }
        .accessibilityIdentifier("labs-multi-server-done")
    }

    @ViewBuilder private func standardLists(_ layout: LabSidebarLayout) -> some View {
        Group {
            Section {
                if layout.showsList(.today) {
                    Button {
                        destination = .today
                    } label: {
                        Label {
                            lab("Today")
                        } icon: {
                            Image(systemName: "sun.max")
                        }
                    }
                    .accessibilityIdentifier("labs-today")
                }
                if layout.showsList(.inbox) {
                    Button {
                        destination = .inbox
                    } label: {
                        Label {
                            lab("Inbox")
                        } icon: {
                            Image(systemName: "tray")
                        }
                    }
                    .accessibilityIdentifier("labs-inbox")
                }
                Menu {
                    Button {
                        destination = .upcoming
                    } label: {
                        lab("Upcoming")
                    }
                    Button {
                        destination = .assigned
                    } label: {
                        lab("Assigned to Me")
                    }
                    Button {
                        destination = .search
                    } label: {
                        lab("Search")
                    }
                } label: {
                    HStack {
                        Label {
                            lab("More Lists")
                        } icon: {
                            Image(systemName: "list.bullet")
                        }
                        Spacer()
                        Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                    }
                    .contentShape(.rect)
                }
                .menuIndicator(.hidden)
                .accessibilityIdentifier("labs-more-lists")
            } footer: {
                layout.taskViews.caption
            }
        }
    }

    @ViewBuilder private func servers(_ coordinator: AccountCoordinator, sidebar: LabSidebarModel) -> some View {
        Section {
            ForEach(coordinator.servers) { server in
                HStack {
                    VStack(alignment: .leading) {
                        if let alias = sidebar.layout.alias(for: server.id) {
                            Text(verbatim: alias).font(.headline)
                            Text(verbatim: server.name).foregroundStyle(.secondary)
                        } else {
                            Text(verbatim: server.name).font(.headline)
                        }
                        if server.needsLogin {
                            lab("Sign in again").foregroundStyle(.orange)
                        } else if server.status.isOffline {
                            lab("Offline").foregroundStyle(.secondary)
                        } else if server.status.lastError != nil {
                            lab("Sync problem").foregroundStyle(.orange)
                        } else if let last = server.status.lastSyncedAt {
                            Text(last, style: .relative).foregroundStyle(.secondary)
                        }
                        if !server.needsLogin, let space = server.workspaces.first(where: { $0.id == server.workspace })
                        {
                            WorkspaceText.name(of: space).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Menu {
                        Button {
                            localName = sidebar.layout.alias(for: server.id) ?? ""
                            renaming = server
                        } label: {
                            lab("Rename Locally…")
                        }
                        if service != nil {
                            Button {
                                signIn(coordinator, for: server)
                            } label: {
                                lab("Sign in again")
                            }
                            Button(role: .destructive) {
                                removal = server
                            } label: {
                                lab("Remove from Labs")
                            }
                        }
                    } label: {
                        Label {
                            lab("Server and workspace")
                        } icon: {
                            Image(systemName: "ellipsis.circle")
                        }
                    }
                    .labelStyle(.iconOnly)
                    .accessibilityValue(Text(verbatim: server.name))
                    .accessibilityIdentifier("labs-server-menu-\(server.id.storageValue)")
                    .menuStyle(.borderlessButton)
                }
            }
            ForEach(coordinator.unavailable, id: \.self) { name in
                LabeledContent {
                    Button {
                        do { try coordinator.retry(name) } catch { problem = LabProblem(error) }
                    } label: {
                        lab("Retry")
                    }
                } label: {
                    lab("Could not open")
                    Text(verbatim: name)
                }
            }
            if service != nil, coordinator.servers.count + coordinator.unavailable.count < AccountCoordinator.limit {
                Button {
                    signIn(coordinator)
                } label: {
                    Label {
                        lab("Add server")
                    } icon: {
                        Image(systemName: "plus")
                    }
                }
            }
        } header: {
            service == nil ? lab("Sample servers") : lab("Test servers")
        }
    }

    private func start(samples: Bool) {
        guard LabsAccessGate.shared.isMultiServerLabAvailable else { return }
        guard !Self.inUse else { problem = LabProblem(AccountCoordinator.Failure.busy); return }
        do {
            if samples {
                coordinator = try AccountCoordinator.samples()
                actions = LabTaskActions(draft: LabCaptureDraftStore().load())
            } else {
                let presenter = TimeLimitedAccessLogin(
                    access.presenter,
                    cancel: { [access] in
                        await access.finish(.cancelled)
                    })
                let pair = try AccountCoordinator.labs(presenter: presenter)
                coordinator = pair.0
                service = pair.1
            }
            let key = samples ? "OpenTodoSampleLabSidebar" : "OpenTodoLabSidebar"
            sidebar = LabSidebarModel(store: LabSidebarStore(key: key))
            Self.inUse = true
            coordinator?.setActive(phase == .active)
        } catch { problem = LabProblem(error) }
    }

    private func stop() async {
        guard let current = coordinator, !closing else { return }
        closing = true
        await current.close()
        coordinator = nil
        actions = LabTaskActions()
        sidebar = nil
        service = nil
        destination = nil
        Self.inUse = false
        closing = false
    }

    private func signIn(_ coordinator: AccountCoordinator, for server: AccountCoordinator.Server? = nil) {
        guard let service else { return }
        let model = SignInModel(service: service, defaultServer: server?.name ?? "")
        model.onFinish = { [weak model] result in
            guard LabsAccessGate.shared.isMultiServerLabAvailable, let model, login?.model === model else { return }
            login = nil
            do { try coordinator.connect(result, renewing: server?.id) } catch { loginProblem = LabProblem(error) }
        }
        login = LabLogin(model: model)
    }
}

private struct LabLogin: Identifiable {
    let id = UUID()
    let model: SignInModel
}

func lab(_ key: LocalizedStringKey) -> Text { Text(key, tableName: "MultiServer") }

private struct LabProblem: Identifiable {
    let id = UUID()
    let message: Text

    init(_ error: any Error) {
        switch error as? AccountCoordinator.Failure {
        case .identity: message = lab("Use a different server or renew the original account with a confirmed identity.")
        case .capacity: message = lab("Labs supports two servers.")
        case .pendingChanges: message = lab("This server still has unsent changes. Refresh before removing it.")
        case .busy: message = lab("Close the other test window first.")
        case .missing: message = lab("This server or workspace is no longer available.")
        default: message = lab("Labs could not read or save all local data. Check storage and sign in again.")
        }
    }
}

extension LabSidebarLayout {
    /// Keep the origin visible even when two aliases match.
    @MainActor func displayName(_ server: AccountCoordinator.Server) -> String {
        guard let alias = alias(for: server.id) else { return server.name }
        return "\(alias) · \(server.name)"
    }
}

struct LabServerPicker: View {
    let coordinator: AccountCoordinator
    let sidebar: LabSidebarModel
    let select: (Routed<WorkspaceID?>) -> Void
    @State private var models: [RouteOwner: WorkspaceSwitcherModel] = [:]

    var body: some View {
        let servers = coordinator.browsableServers
        if let current = coordinator.pickerServer {
            Menu {
                ForEach(servers) { server in
                    Section {
                        if server.workspaces.isEmpty {
                            choice(server, workspace: nil)
                        } else {
                            ForEach(server.workspaces) { workspace in
                                choice(server, workspace: workspace)
                            }
                        }
                    } header: {
                        Text(verbatim: sidebar.layout.displayName(server))
                    }
                }
            } label: {
                HStack {
                    VStack(alignment: .leading) {
                        Text(verbatim: sidebar.layout.displayName(current)).font(.headline)
                        if let space = current.workspaces.first(where: { $0.id == current.workspace }) {
                            WorkspaceText.name(of: space)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").accessibilityHidden(true)
                }
                .contentShape(.rect)
            }
            .menuIndicator(.hidden)
            .accessibilityHint(lab("Server and workspace"))
            .disabled(coordinator.busy)
            .accessibilityIdentifier("labs-server-picker")
            .task(id: servers.map { ObjectIdentifier($0) }) {
                // Observe each repository once while the picker is on screen. Menu
                // contents alone do not have a reliable appearance lifecycle.
                let pairs = servers.map { ($0.id, WorkspaceSwitcherModel(repository: $0.repository)) }
                models = Dictionary(uniqueKeysWithValues: pairs)
                await withDiscardingTaskGroup { group in
                    for (_, model) in pairs {
                        group.addTask { await model.run() }
                    }
                }
            }
        }
    }

    private func choice(_ server: AccountCoordinator.Server, workspace: Workspace?) -> some View {
        let active = server.id == coordinator.pickerServer?.id && workspace?.id == server.workspace
        let space = workspace.map { WorkspaceText.name(of: $0) } ?? lab("No workspace")
        let owner = Text(verbatim: sidebar.layout.displayName(server))
        // System menus can drop per-item accessibility overrides. Keep the owner
        // in the actual title whenever another server could offer the same choice.
        let title = coordinator.browsableServers.count > 1 ? Text("\(space) · \(owner)") : space
        let counts = models[server.id].flatMap { model in
            model.workspaces == server.workspaces ? model.pickerCounts(for: workspace?.id) : nil
        }
        return Button {
            select(Routed(workspace?.id, owner: server.id))
        } label: {
            if active {
                Label {
                    title
                } icon: {
                    Image(systemName: "checkmark")
                }
            } else {
                title
            }
            if let counts { WorkspaceText.counts(counts) }
        }
        .accessibilityLabel(Text("\(owner) · \(space)"))
        .accessibilityValue(counts.map { WorkspaceText.counts($0) } ?? Text(verbatim: ""))
        .accessibilityAddTraits(active ? .isSelected : [])
        .id(Routed(workspace?.id, owner: server.id))
        .accessibilityIdentifier("labs-choice-\(server.id.storageValue)-\(workspace?.id.rawValue ?? "")")
    }
}
