import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoModel
import OpenTodoRepository

// Where Add Task (Siri, Shortcuts) may store a task without a project while several accounts
// are signed in, and the write itself (issue #60). The open account keeps its repository. An
// account that is not open is read as Combined Lists read it, and gets the task in its own
// database and outbox. The window keeps its account. The caller requests sync after the local write.

extension AccountSession {
    /// The Inboxes a task without a project can go to now; `nil` with a single account and for
    /// demo or fixture data, where there is nothing to choose.
    ///
    /// - An ordinary open account offers the Inbox of each of its workspaces, a protected one
    ///   only the Inbox it shows (``IntentDestination/openProtectedAccount``).
    /// - Another account offers its Inboxes while it is active, known to be unencrypted, and its
    ///   database on this device passes the checks of ``CombinedServer``. An encrypted one offers
    ///   none, because it can only be written to while it is open and unlocked.
    ///
    /// - Parameter target: The open account, as the intent found it at its start.
    /// - Throws: ``IntentCaptureUnavailable`` when `target` is not open any more, or an account
    ///   changed while the others were read.
    public func intentDestinations(for target: IntentTarget) async throws -> IntentCaptureOptions? {
        guard case let .account(open) = target.owner, enrolledAccounts.count > 1 else { return nil }
        let accounts = enrolledAccounts
        guard isOpen(target), let current = accounts.first(where: { $0.id == open }) else {
            throw IntentCaptureUnavailable()
        }
        var destinations: [IntentDestination] = []
        var isPartial = false
        for account in [current] + accounts.filter({ $0.id != open }) {
            if account.id == open, !isOrdinary(current) {
                destinations.append(.openProtectedAccount)
            } else if let server = await inboxes(of: account, for: target) {
                destinations += server.sources.map {
                    IntentDestination.inbox(IntentInbox(id: $0.id, workspace: $0.workspace))
                }
            } else if account.account.encryptionEnabled != true {
                isPartial = true
            }
        }
        guard isOpen(target), enrolledAccounts.map(IntentAccountAccess.init) == accounts.map(IntentAccountAccess.init)
        else { throw IntentCaptureUnavailable() }
        return IntentCaptureOptions(openOwner: target.owner, destinations: destinations, isPartial: isPartial)
    }

    /// Stores `draft`, which has no project, in exactly `inbox`, whichever workspace or account
    /// is shown. The account, its access and the workspace are checked again first. The
    /// caller's `mayWrite` and the state of the accounts are asked last, right before the write.
    ///
    /// - Returns: The repository that holds the task, with its owner: `target` for the open
    ///   account. The caller can ask the destination’s own engine to flush after this returns.
    /// - Throws: Nothing was stored then.
    public func store(
        _ draft: TaskDraft, in inbox: IntentInbox, for target: IntentTarget, mayWrite: @MainActor () -> Bool
    ) async throws -> IntentTarget {
        guard draft.projectID == nil, isOpen(target), case let .account(id) = inbox.id.owner,
            let account = enrolledAccounts.first(where: { $0.id == id })
        else { throw IntentCaptureUnavailable() }
        let access = IntentAccountAccess(account)
        func mayStillWrite() -> Bool {
            isOpen(target) && isOrdinary(account)
                && enrolledAccounts.contains { IntentAccountAccess($0) == access } && mayWrite()
        }
        guard mayStillWrite(), let server = await inboxes(of: account, for: target),
            server.sources.contains(where: { $0.id == inbox.id })
        else { throw IntentCaptureUnavailable() }
        var task = TaskItem(draft: draft, id: .generate(), createdAt: Date())
        // `nil` in the default workspace, as everywhere (``WorkspaceScope/workspaceIDForNewItems``).
        task.workspaceID =
            WorkspaceScope(
                workspaces: server.sources.compactMap(\.workspace), projects: [], chosen: inbox.id.value
            ).workspaceIDForNewItems
        let command = Command.create(id: .generate(), task: task)

        // Not through the workspace the open account shows, which would place the task there.
        var open = inbox.id.owner == target.owner ? target.repository.unscoped : nil
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        if open == nil { open = combinedFixtures[id] }
        #endif
        if let open {
            guard mayStillWrite() else { throw IntentCaptureUnavailable() }
            try await open.perform(command)
            return inbox.id.owner == target.owner ? target : IntentTarget(repository: open, owner: inbox.id.owner)
        }

        return try await withInactiveRepository(for: account) { repository in
            guard mayStillWrite() else { throw IntentCaptureUnavailable() }
            try await repository.perform(command)
            return IntentTarget(repository: repository, owner: inbox.id.owner)
        }
    }

    /// Whether `target` is the open account's own repository, and no server change or sign-out
    /// is under way. An account list that can't be read says nothing about any account. Unlike
    /// Combined Lists this goes on while the user signs in again: the repository stays the same
    /// until that is done, and a task said to Siri meanwhile must not be lost.
    private func isOpen(_ target: IntentTarget) -> Bool {
        guard integrationAccounts != nil, !isChangingServer, !isInTransition, let account, let repository
        else { return false }
        return target.owner == .account(account.id) && target.isBound(to: repository)
    }

    /// Whether `account` is known to be unencrypted and, while it is the open one, its session
    /// does not withhold its content.
    private func isOrdinary(_ account: StoredAccount) -> Bool {
        account.account.encryptionEnabled == false
            && (account.id != self.account?.id || contentExposure == .allowed)
    }

    /// The Inboxes of `account` from its data on this device; `nil` when it may not be used or
    /// can't be read. The open account counts also while its sign-in has expired: as in its
    /// windows, a new task then waits in its outbox.
    private func inboxes(of account: StoredAccount, for target: IntentTarget) async -> CombinedServer? {
        guard isOrdinary(account) else { return nil }
        let owner = RouteOwner.account(account.id)
        var open = owner == target.owner ? target.repository.unscoped : nil
        guard open != nil || account.status == .active else { return nil }
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        if open == nil { open = combinedFixtures[account.id] }
        #endif
        let server: CombinedServer
        if let open {
            guard let workspaces = await currentValue(of: open.workspaces()) else { return nil }
            let scope = WorkspaceScope(workspaces: workspaces, projects: [], chosen: nil)
            server = CombinedServer(owner: owner, groups: WorkspaceGroup.split([], scope: scope, parents: [:]))
        } else {
            guard let user = account.account.userID, !user.isEmpty, let url = closedDatabase(of: account.id),
                let cached = try? await CombinedServer.cached(.search(""), at: url, owner: owner, user: user)
            else { return nil }
            server = cached.server
        }
        return server.isUnavailable ? nil : server
    }

    /// The database of an account that is not open, beside the open account's folder; `nil`
    /// without files on this device and for an ID that is no plain folder name.
    private func closedDatabase(of account: AccountID) -> URL? {
        guard account != self.account?.id, let folder = dataFolder?.url else { return nil }
        let url = AccountDataFolder(
            url: folder.deletingLastPathComponent().appendingPathComponent(account.rawValue, isDirectory: true)
        ).database
        return url.deletingLastPathComponent().lastPathComponent == account.rawValue ? url : nil
    }
}

/// What decides whether an account may get a task. Its name or its server's version can change
/// while Add Task reads, and that is no reason to refuse.
private struct IntentAccountAccess: Hashable {
    let id: AccountID
    let server: ServerAddress
    let userID: String?
    let encryptionEnabled: Bool?
    let status: AccountStatus

    init(_ stored: StoredAccount) {
        id = stored.id
        server = stored.account.server
        userID = stored.account.userID
        encryptionEnabled = stored.account.encryptionEnabled
        status = stored.status
    }
}
