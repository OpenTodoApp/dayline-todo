#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// Settings › Apple Watch › Projects on Apple Watch (issue #97): the favorite projects of the
/// current workspace. Here because with one account no other screen offers favorites. Not shown
/// without a live account whose content may be shown.
struct WatchProjectsSettings: View {
    @Environment(\.serverAccounts) private var accounts

    var body: some View {
        if let session = accounts?.session, let account = session.account, let repository = session.repository,
            session.contentExposure == .allowed
        {
            Section {
                if ServerFavorites.shared.allowsFavorites(account) {
                    NavigationLink {
                        WatchProjectsPicker(account: account, repository: repository)
                            .id(account.id)
                    } label: {
                        Text("Projects on Apple Watch", tableName: "WatchProjects")
                    }
                    .accessibilityIdentifier("settings-watch-projects")
                }
            } footer: {
                if ServerFavorites.shared.allowsFavorites(account) {
                    Text(
                        "Your Watch also shows Inbox, the next 7 days and up to three favorite projects.",
                        tableName: "WatchProjects")
                } else {
                    Text(
                        "Your Watch also shows Inbox and the next 7 days. Favorite projects aren't available for this account.",
                        tableName: "WatchProjects")
                }
            }
        }
    }
}

private struct WatchProjectsPicker: View {
    let account: StoredAccount
    let repository: any Repository

    /// `nil` until the projects are known.
    @State private var scope: WorkspaceScope?

    @Environment(\.serverAccounts) private var accounts

    var body: some View {
        Form {
            if let scope, isAccountOpen {
                let workspace = scope.current ?? scope.workspaces.first(where: \.isDefault)?.id
                let projects = scope.projects(scope.allProjects).filter {
                    ServerFavorites.canOpen($0.id, in: workspace, scope: scope)
                }
                Section {
                    ForEach(projects) { project in
                        Toggle(isOn: isFavorite(project, in: workspace)) {
                            Text(verbatim: project.name)
                        }
                    }
                    if projects.isEmpty {
                        Text("No projects", tableName: "WatchProjects")
                            .foregroundStyle(.secondary)
                    }
                } footer: {
                    Text(
                        "The projects you turn on are your favorites. Your Watch shows the first three of the current workspace.",
                        tableName: "WatchProjects")
                }
            }
        }
        .navigationTitle(Text("Projects on Apple Watch", tableName: "WatchProjects"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let selection = WorkspaceSelection(
                account: account.id.rawValue, store: UserDefaultsWorkspaceChoiceStore())
            for await scope in WorkspaceScopedRepository(base: repository, selection: selection).scopes() {
                self.scope = scope
            }
        }
    }

    private var isAccountOpen: Bool {
        guard let session = accounts?.session else { return false }
        return session.account?.id == account.id && session.contentExposure == .allowed
    }

    private func isFavorite(_ project: Project, in workspace: WorkspaceID?) -> Binding<Bool> {
        let favorites = ServerFavorites.shared
        return Binding {
            favorites.isFavorite(account: account, project: project.id)
        } set: { isOn in
            guard isAccountOpen, favorites.isFavorite(account: account, project: project.id) != isOn else { return }
            favorites.toggle(account: account, project: project, workspace: workspace)
        }
    }
}
#endif
