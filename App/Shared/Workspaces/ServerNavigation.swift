import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    @Entry var serverAccounts: AppAccounts?
    @Entry var serverNavigation: ServerNavigation?
}

/// Only the initiating window follows a shortcut. All windows change account.
@Observable
@MainActor
final class ServerNavigation {
    struct Request: Equatable {
        let owner: RouteOwner
        let workspace: WorkspaceID?
        let project: ProjectID?
        let id = UUID()

        init(project: ProjectRef, workspace: WorkspaceID?) {
            owner = project.owner
            self.workspace = workspace
            self.project = project.value
        }

        init(workspace: WorkspaceID, owner: RouteOwner) {
            self.owner = owner
            self.workspace = workspace
            project = nil
        }

        var destination: SidebarItem { project.map(SidebarItem.project) ?? .inbox }
    }

    private(set) var pending: Request?
    private var opening: UUID?
    private(set) var workspaceFailed = false
    var failed = false

    func open(_ request: Request, accounts: AppAccounts) {
        pending = nil
        opening = nil
        guard let session = accounts.session, !session.isInTransition, !session.isChangingServer,
            !session.gate.isRenewingSignIn,
            let target = session.enrolledAccounts.first(where: { RouteOwner.account($0.id) == request.owner }),
            target.account.encryptionEnabled == false, target.status == .active
        else {
            reject(request)
            return
        }
        guard target.id != session.account?.id else {
            pending = request
            return
        }
        opening = request.id
        Task {
            guard opening == request.id else { return }
            do {
                try await session.switchServer(to: target.id)
                await session.waitUntilOpened()
            } catch {
                if opening == request.id { reject(request) }
                return
            }
            guard opening == request.id else { return }
            opening = nil
            guard let current = session.account, current.id == target.id,
                current.account.server == target.account.server, current.account.userID == target.account.userID,
                current.status == .active, current.account.encryptionEnabled == false,
                session.contentExposure == .allowed, session.repository != nil
            else {
                reject(request)
                return
            }
            pending = request
        }
    }

    private func reject(_ request: Request) {
        opening = nil
        pending = nil
        workspaceFailed = request.project == nil
        failed = true
    }

    /// Check the full directory, including inherited workspaces, even if the
    /// requested workspace was the only one last time this account was open.
    static func canOpen(_ request: Request, owner: RouteOwner, scope: WorkspaceScope) -> Bool {
        guard request.owner == owner, case .account = owner else { return false }
        if let project = request.project {
            return ServerFavorites.canOpen(project, in: request.workspace, scope: scope)
        }
        guard let id = request.workspace, id.isWellFormed else { return false }
        let matches = scope.workspaces.filter { $0.id == id }
        return matches.count == 1 && !EncryptedValue.isEncrypted(matches[0].name)
    }

    func follow(_ lists: TaskLists, accounts: AppAccounts, open: (SidebarItem, WorkspaceID?) -> Void) async {
        guard let request = pending, request.owner == lists.owner,
            let repository = lists.repository as? WorkspaceScopedRepository
        else { return }
        for await scope in repository.scopes() {
            guard !Task.isCancelled, pending == request else { return }
            guard accounts.repository as AnyObject === repository,
                let session = accounts.session, let current = session.account,
                request.owner == .account(current.id), current.status == .active, session.contentExposure == .allowed,
                current.account.encryptionEnabled == false, Self.canOpen(request, owner: lists.owner, scope: scope)
            else {
                reject(request)
                return
            }
            if let workspace = request.workspace, scope.isPartitioned, scope.current != workspace {
                repository.selection.choose(workspace)
                continue
            }
            pending = nil
            open(request.destination, request.workspace)
            return
        }
    }
}

extension View {
    func followsServerNavigation(_ lists: TaskLists, open: @escaping (SidebarItem, WorkspaceID?) -> Void) -> some View {
        modifier(FollowServerNavigation(lists: lists, open: open))
    }
}

private struct FollowServerNavigation: ViewModifier {
    @Environment(\.serverNavigation) private var navigation
    @Environment(\.serverAccounts) private var accounts
    let lists: TaskLists
    let open: (SidebarItem, WorkspaceID?) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: lists.workspaces.pickerSnapshot, initial: true) { _, snapshot in
                if let snapshot { accounts?.remember(snapshot, from: lists) }
            }
            .task(id: navigation?.pending?.id) {
                if let accounts { await navigation?.follow(lists, accounts: accounts, open: open) }
            }
    }
}
