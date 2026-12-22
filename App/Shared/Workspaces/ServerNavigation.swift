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
        enum Action: Equatable {
            case browse
            case task(TaskID)
            case capture
            /// The user chose a server without cached workspace information.
            /// Open its existing selection and show it before any entry.
            case resumeCapture
        }

        let action: Action
        let owner: RouteOwner
        let workspace: WorkspaceID?
        let project: ProjectID?
        let id = UUID()

        init(project: ProjectRef, workspace: WorkspaceID?) {
            action = .browse
            owner = project.owner
            self.workspace = workspace
            self.project = project.value
        }

        init(workspace: WorkspaceID, owner: RouteOwner) {
            action = .browse
            self.owner = owner
            self.workspace = workspace
            project = nil
        }

        init(source: WorkspaceRef, action: Action) {
            self.action = action
            owner = source.owner
            workspace = source.value
            project = nil
        }

        var destination: SidebarItem { project.map(SidebarItem.project) ?? .inbox }
    }

    private(set) var pending: Request?
    private var opening: UUID?
    private(set) var switchFailed = false
    private(set) var taskFailed = false
    private(set) var workspaceFailed = false
    var failed = false

    func open(_ request: Request, accounts: AppAccounts) {
        switchFailed = false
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
                if opening == request.id {
                    switchFailed = true
                    reject(request)
                }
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
        if case .task = request.action { taskFailed = true } else { taskFailed = false }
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
        if request.action == .resumeCapture { return request.workspace == nil }
        guard let id = request.workspace else { return request.action != .browse && scope.workspaces.isEmpty }
        guard id.isWellFormed else { return false }
        let matches = scope.workspaces.filter { $0.id == id }
        return matches.count == 1 && !EncryptedValue.isEncrypted(matches[0].name)
    }

    /// An inactive server's row may be stale. Resolve the current task and any
    /// inherited destination strictly, even when only one workspace remains.
    static func canOpenTask(
        _ request: Request, owner: RouteOwner, scope: WorkspaceScope, tasks: [TaskID: TaskItem]
    ) -> Bool {
        guard case let .task(id) = request.action, canOpen(request, owner: owner, scope: scope) else { return false }
        var next = id
        var visited = Set<TaskID>()
        while visited.insert(next).inserted, let task = tasks[next], task.id == next,
            !task.isDeleted, !task.isTitleEncrypted, !task.areNotesEncrypted
        {
            if let project = task.projectID {
                return ServerFavorites.canOpen(project, in: request.workspace, scope: scope)
            }
            guard let parent = task.parentID else {
                if let workspace = task.workspaceID { return workspace == request.workspace }
                if scope.workspaces.isEmpty { return request.workspace == nil }
                let defaults = scope.workspaces.filter(\.isDefault)
                return defaults.count == 1 && defaults.first?.id == request.workspace
            }
            next = parent
        }
        return false
    }

    private func validateTask(_ request: Request, repository: WorkspaceScopedRepository) async -> Bool {
        guard case let .task(id) = request.action else { return true }
        var tasks: [TaskID: TaskItem] = [:]
        var next: TaskID? = id
        while let key = next, tasks[key] == nil, !Task.isCancelled,
            let task = try? await repository.currentTask(key)
        {
            tasks[key] = task
            next = task.projectID == nil ? task.parentID : nil
        }
        guard let scope = try? await repository.currentScope(),
            !scope.isPartitioned || scope.current == request.workspace
        else { return false }
        return Self.canOpenTask(request, owner: request.owner, scope: scope, tasks: tasks)
    }

    func follow(_ lists: TaskLists, accounts: AppAccounts, open: (Request) -> Void) async {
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
            let valid = await validateTask(request, repository: repository)
            guard !Task.isCancelled, pending == request else { return }
            guard valid, accounts.repository as AnyObject === repository, session.account == current,
                session.contentExposure == .allowed, !session.isChangingServer, !session.isInTransition
            else {
                reject(request)
                return
            }
            pending = nil
            open(request)
            return
        }
    }
}

extension View {
    func followsServerNavigation(_ lists: TaskLists, open: @escaping (ServerNavigation.Request) -> Void) -> some View {
        modifier(FollowServerNavigation(lists: lists, open: open))
    }
}

private struct FollowServerNavigation: ViewModifier {
    @Environment(\.serverNavigation) private var navigation
    @Environment(\.serverAccounts) private var accounts
    let lists: TaskLists
    let open: (ServerNavigation.Request) -> Void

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
