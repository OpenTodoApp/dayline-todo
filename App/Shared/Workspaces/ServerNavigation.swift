import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

extension EnvironmentValues {
    @Entry var serverAccounts: AppAccounts?
    @Entry var serverNavigation: ServerNavigation?
}

/// A request belongs to the window that opened the pin. The app can rebuild the
/// window's entire list hierarchy while the account changes.
@Observable
@MainActor
final class ServerNavigation {
    struct Request: Equatable {
        let project: ProjectRef
        let workspace: WorkspaceID?
        let id = UUID()
    }

    private(set) var pending: Request?
    var failed = false

    func open(_ project: ProjectRef, workspace: WorkspaceID?, accounts: AppAccounts) {
        guard let session = accounts.session, !session.isInTransition, !session.isChangingServer,
            !session.gate.isRenewingSignIn,
            let target = session.enrolledAccounts.first(where: { RouteOwner.account($0.id) == project.owner }),
            target.account.encryptionEnabled == false, target.status == .active
        else {
            failed = true
            return
        }
        let request = Request(project: project, workspace: workspace)
        pending = request
        guard target.id != session.account?.id else { return }
        Task {
            guard pending == request else { return }
            do {
                try await session.switchServer(to: target.id)
            } catch {
                if pending == request { reject() }
            }
        }
    }

    func reject() {
        pending = nil
        failed = true
    }

    /// Check the full, unfiltered project list, including inherited workspaces.
    /// A vanished workspace must never resolve to the default by accident.
    static func canOpen(_ request: Request, owner: RouteOwner, scope: WorkspaceScope) -> Bool {
        request.project.owner == owner
            && ServerFavorites.canOpen(request.project.value, in: request.workspace, scope: scope)
    }

    func follow(_ lists: TaskLists, open: (ProjectID, WorkspaceID?) -> Void) async {
        guard let request = pending, request.project.owner == lists.owner,
            let repository = lists.repository as? WorkspaceScopedRepository
        else { return }
        for await scope in repository.scopes() {
            guard !Task.isCancelled, pending == request else { return }
            guard Self.canOpen(request, owner: lists.owner, scope: scope) else {
                reject()
                return
            }
            if let workspace = request.workspace, scope.isPartitioned, scope.current != workspace {
                repository.selection.choose(workspace)
                continue
            }
            pending = nil
            open(request.project.value, request.workspace)
            return
        }
    }
}

extension View {
    func followsServerFavorite(_ lists: TaskLists, open: @escaping (ProjectID, WorkspaceID?) -> Void) -> some View {
        modifier(FollowServerFavorite(lists: lists, open: open))
    }
}

private struct FollowServerFavorite: ViewModifier {
    @Environment(\.serverNavigation) private var navigation
    let lists: TaskLists
    let open: (ProjectID, WorkspaceID?) -> Void

    func body(content: Content) -> some View {
        content.task(id: navigation?.pending?.id) {
            await navigation?.follow(lists, open: open)
        }
    }
}
