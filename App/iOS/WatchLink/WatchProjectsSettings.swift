#if os(iOS)
import OpenTodoFeatures
import OpenTodoModel
import OpenTodoRepository
import SwiftUI

/// Settings › Apple Watch › Projects on Apple Watch (issue #97): the favorite projects of the
/// current workspace. Here because with one account no other screen offers favorites. Not shown
/// without a live account whose content may be shown.
///
/// An encrypted account (issue #81) has no favorites. While it is unlocked, its projects are
/// chosen here for the Watch alone, and only their IDs are kept (``ProtectedWatchProjects``).
struct WatchProjectsSettings: View {
    @Environment(\.serverAccounts) private var accounts

    var body: some View {
        if let session = accounts?.session, let account = session.account, let repository = session.repository,
            session.namesProjects(of: repository)
        {
            let protected =
                session.contentExposure == .restricted ? ProtectedWatchProjects(folder: session.dataFolder) : nil
            let allowsProjects = protected != nil || ServerFavorites.shared.allowsFavorites(account)
            Section {
                if allowsProjects {
                    NavigationLink {
                        WatchProjectsPicker(account: account, repository: repository, protected: protected)
                            .id(account.id)
                    } label: {
                        Text("Projects on Apple Watch", tableName: "WatchProjects")
                    }
                    .accessibilityIdentifier("settings-watch-projects")
                }
            } footer: {
                if allowsProjects {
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
    /// Where an encrypted account's choice is kept; `nil` for an account with favorites.
    let protected: ProtectedWatchProjects?

    /// `nil` until the projects are known, and while the account may not be shown.
    @State private var scope: WorkspaceScope?
    /// The choice in ``protected``.
    @State private var chosen: [ProjectID] = []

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
        .task(id: isAccountOpen) {
            // Locked meanwhile: no name stays here either.
            scope = nil
            guard isAccountOpen else { return }
            chosen = protected?.chosen ?? []
            let selection = WorkspaceSelection(
                account: account.id.rawValue, store: UserDefaultsWorkspaceChoiceStore())
            for await scope in WorkspaceScopedRepository(base: repository, selection: selection).scopes() {
                self.scope = scope
            }
        }
    }

    private var isAccountOpen: Bool {
        guard let session = accounts?.session else { return false }
        return session.account?.id == account.id && session.namesProjects(of: repository)
    }

    private func isFavorite(_ project: Project, in workspace: WorkspaceID?) -> Binding<Bool> {
        if let protected {
            return Binding {
                chosen.contains(project.id)
            } set: { isOn in
                guard isAccountOpen else { return }
                chosen = protected.set(project.id, isOn: isOn)
            }
        }
        let favorites = ServerFavorites.shared
        return Binding {
            favorites.isFavorite(account: account, project: project.id)
        } set: { isOn in
            guard isAccountOpen, favorites.isFavorite(account: account, project: project.id) != isOn else { return }
            favorites.toggle(account: account, project: project, workspace: workspace)
        }
    }
}

extension AccountSession {
    /// Whether the projects of `repository` may be named here: an ordinary account's, or those of
    /// an encrypted one while its session is verified and unlocked.
    fileprivate func namesProjects(of repository: any Repository) -> Bool {
        guard let account else { return false }
        return contentExposure == .allowed
            || isUnlocked(for: IntentTarget(repository: repository, owner: .account(account.id)))
    }
}
#endif
