import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

// Where Add Task (Siri, Shortcuts) may store a task without a project while several accounts
// are signed in, and the write itself (issue #60). The open account keeps its repository. An
// account that is not open is read as Combined Lists read it, and gets the task in its own
// database and outbox. The window keeps its account. The caller requests sync after the local write.
// All of this also works while no account is open but others are signed in: after signing out of the
// open one, or when its database can't be opened.

extension AccountSession {
    /// The Inboxes a task without a project can go to now; `nil` where there is nothing to choose:
    /// for demo or fixture data, without any account, and with a single account that is open.
    ///
    /// - A single account has a choice too once a default was set, is lost or can't be read: the
    ///   default may be another of its workspaces, or an account that is gone. Its Inbox never
    ///   takes the task in place of those unasked.
    /// - An ordinary open account offers the Inbox of each of its workspaces, a protected one
    ///   only the Inbox it shows (``IntentDestination/openProtectedAccount``). So does one that was
    ///   reported as encrypted (``isReportedEncrypted``), and it names no workspace. A default of its
    ///   own still counts.
    /// - Another account offers its Inboxes while it is active, known to be unencrypted, and its
    ///   database on this device passes the checks of ``CombinedServer``. An encrypted one offers
    ///   none, because it can only be written to while it is open and unlocked. One that was reported
    ///   as encrypted offers none until its new sign-in.
    ///
    /// - Parameters:
    ///   - target: The open account, as the intent found it at its start; `nil` when none was open.
    ///   - preference: Default for New Tasks as it is now.
    /// - Throws: ``IntentCaptureUnavailable`` when `target` is not open any more, or an account
    ///   changed while the others were read.
    public func intentDestinations(
        for target: IntentTarget?, preference: IntentCaptureDefault = .ask
    ) async throws -> IntentCaptureOptions? {
        var open: AccountID?
        if let target {
            guard case let .account(id) = target.owner else { return nil }
            open = id
        }
        let accounts = enrolledAccounts
        if accounts.isEmpty || (accounts.count == 1 && open != nil && preference == .ask) { return nil }
        guard isCurrent(target), open == nil || accounts.contains(where: { $0.id == open }) else {
            throw IntentCaptureUnavailable()
        }
        var destinations: [IntentDestination] = []
        var isPartial = false
        for account in accounts.filter({ $0.id == open }) + accounts.filter({ $0.id != open }) {
            if account.id == open, !isOrdinary(account) {
                destinations.append(.openProtectedAccount)
            } else if account.id == open, isReportedEncrypted {
                destinations.append(await reportedInbox(of: account, for: target, preference: preference))
            } else if let server = await inboxes(of: account, for: target) {
                destinations += server.sources.map {
                    IntentDestination.inbox(IntentInbox(id: $0.id, workspace: $0.workspace))
                }
            } else if account.account.encryptionEnabled != true || account.id == self.account?.id {
                isPartial = true
            }
        }
        let unchanged = enrolledAccounts.map(IntentAccountAccess.init) == accounts.map(IntentAccountAccess.init)
        guard isCurrent(target), unchanged else { throw IntentCaptureUnavailable() }
        return IntentCaptureOptions(
            openOwner: target?.owner, destinations: destinations, isPartial: isPartial,
            isSingleAccount: accounts.count == 1)
    }

    /// Stores `draft`, which has no project, in exactly `inbox`, whichever workspace or account
    /// is shown. The account, its access and the workspace are checked again first. The
    /// caller's `mayWrite` and the state of the accounts are asked last, right before the write.
    ///
    /// Before a workspace other than the default one gets the task, the account's server is asked
    /// whether it is still there (``hasCurrentWorkspaces(_:)``). Without an answer the open
    /// account stores the task as its windows would. For any other account it waits in the shared
    /// folder, bound to this Inbox, as a share does: ``ShareCapture`` stores it once the server
    /// confirmed the workspace, and it is offered for review if that is gone.
    ///
    /// - Parameter target: As for ``intentDestinations(for:preference:)``.
    /// - Returns: The repository of the account that gets the task, with its owner: `target` for the
    ///   open account. For any other, ``sendInactiveCapture(_:)`` sends the task. Also whether the
    ///   task still waits (``IntentCaptureReceipt/isWaiting``).
    /// - Throws: ``IntentCaptureUnavailable``, or the failed write. Nothing was stored then.
    public func store(
        _ draft: TaskDraft, in inbox: IntentInbox, for target: IntentTarget?, mayWrite: @MainActor () -> Bool
    ) async throws -> IntentCaptureReceipt {
        guard draft.projectID == nil, isCurrent(target), case let .account(id) = inbox.id.owner,
            let account = enrolledAccounts.first(where: { $0.id == id })
        else { throw IntentCaptureUnavailable() }
        let access = IntentAccountAccess(account)
        func mayStillWrite() -> Bool {
            isCurrent(target) && isOrdinary(account)
                && enrolledAccounts.contains { IntentAccountAccess($0) == access } && mayWrite()
        }
        guard mayStillWrite(), var server = await inboxes(of: account, for: target) else {
            throw IntentCaptureUnavailable()
        }
        // Not through the workspace the open account shows, which would place the task there.
        let isOpen = inbox.id.owner == target?.owner
        if server.sources.contains(where: { $0.id == inbox.id && $0.workspace?.isDefault == false }) {
            let isConfirmed = await hasCurrentWorkspaces(account)
            // A build without an App Group has no folder to wait in, and stores the task as before.
            if !isConfirmed, !isOpen, let extensionContainer {
                return try await keep(draft, for: inbox, of: account, in: extensionContainer, while: mayStillWrite)
            }
            guard mayStillWrite(), let current = await inboxes(of: account, for: target) else {
                throw IntentCaptureUnavailable()
            }
            server = current
        }
        guard server.sources.contains(where: { $0.id == inbox.id }) else {
            throw IntentCaptureUnavailable(isInboxGone: true)
        }
        var task = TaskItem(draft: draft, id: .generate(), createdAt: Date())
        // `nil` in the default workspace, as everywhere (``WorkspaceScope/workspaceIDForNewItems``).
        task.workspaceID =
            WorkspaceScope(
                workspaces: server.sources.compactMap(\.workspace), projects: [], chosen: inbox.id.value
            ).workspaceIDForNewItems
        let command = Command.create(id: .generate(), task: task)

        var open = isOpen ? target?.repository.unscoped : nil
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        if open == nil { open = combinedFixtures[id] }
        #endif
        if let open {
            guard mayStillWrite() else { throw IntentCaptureUnavailable() }
            try await open.perform(command)
            if isOpen, let target { return IntentCaptureReceipt(target: target) }
            return IntentCaptureReceipt(target: IntentTarget(repository: open, owner: inbox.id.owner))
        }

        return try await withInactiveRepository(for: account) { repository in
            guard mayStillWrite() else { throw IntentCaptureUnavailable() }
            try await repository.perform(command)
            return IntentCaptureReceipt(target: IntentTarget(repository: repository, owner: inbox.id.owner))
        }
    }

    /// Leaves `draft` in the shared folder's queue for exactly `inbox` of `account`, which is not
    /// open and whose server did not answer.
    private func keep(
        _ draft: TaskDraft, for inbox: IntentInbox, of account: StoredAccount, in container: SharedContainer,
        while mayWrite: @MainActor () -> Bool
    ) async throws -> IntentCaptureReceipt {
        // The queue holds nothing else of a task. Add Task gives nothing else either.
        guard draft == TaskDraft(title: draft.title, notes: draft.notes, due: draft.due) else {
            throw IntentCaptureUnavailable()
        }
        let command = ExtensionCommand(
            accountID: account.id.rawValue,
            action: .create(taskID: .generate(), title: draft.trimmedTitle, notes: draft.notes), issuedAt: Date(),
            source: .share, destination: ExtensionCommand.Destination(workspaceID: inbox.id.value), due: draft.due)
        return try await withInactiveRepository(for: account) { repository in
            guard mayWrite() else { throw IntentCaptureUnavailable() }
            try container.enqueue(command)
            return IntentCaptureReceipt(
                target: IntentTarget(repository: repository, owner: inbox.id.owner), isWaiting: true)
        }
    }

    /// Whether `target` is the open account's own repository, and no server change or sign-out
    /// is under way. An account list that can't be read says nothing about any account. Unlike
    /// Combined Lists this goes on while the user signs in again: the repository stays the same
    /// until that is done, and a task said to Siri meanwhile must not be lost.
    ///
    /// Without a target: still no account is open, and none is just opening.
    private func isCurrent(_ target: IntentTarget?) -> Bool {
        guard integrationAccounts != nil, !isChangingServer, !isInTransition else { return false }
        guard let target else { return repository == nil && !isOpeningDatabase }
        guard let account, let repository else { return false }
        return target.owner == .account(account.id) && target.isBound(to: repository)
    }

    /// Whether `account` is known to be unencrypted and, while it is the open one, its session
    /// does not withhold its content. The open one stays ordinary after a report that it is encrypted
    /// now: a new task waits in its outbox with the others. A closed one gets none then.
    private func isOrdinary(_ account: StoredAccount) -> Bool {
        guard account.account.encryptionEnabled == false else { return false }
        return account.id == self.account?.id
            ? contentExposure == .allowed : !account.isWithheldFromExtensions
    }

    /// What the open account offers after the report that it is encrypted now: exactly the default
    /// while that is one of its Inboxes, else the Inbox it shows. Neither names a workspace.
    private func reportedInbox(
        of account: StoredAccount, for target: IntentTarget?, preference: IntentCaptureDefault
    ) async -> IntentDestination {
        guard case let .inbox(id) = preference, id.owner == .account(account.id),
            let server = await inboxes(of: account, for: target), server.sources.contains(where: { $0.id == id })
        else { return .openProtectedAccount }
        return .inbox(IntentInbox(id: id, workspace: nil))
    }

    /// The Inboxes of `account` from its data on this device; `nil` when it may not be used or
    /// can't be read. The open account counts also while its sign-in has expired: as in its
    /// windows, a new task then waits in its outbox.
    private func inboxes(of account: StoredAccount, for target: IntentTarget?) async -> CombinedServer? {
        guard isOrdinary(account) else { return nil }
        let owner = RouteOwner.account(account.id)
        var open = owner == target?.owner ? target?.repository.unscoped : nil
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
            guard let user = account.account.userID, !user.isEmpty,
                let url = closedDataFolder(of: account.id)?.database,
                let cached = try? await CombinedServer.cached(.search(""), at: url, owner: owner, user: user)
            else { return nil }
            server = cached.server
        }
        return server.isUnavailable ? nil : server
    }
}

/// What decides whether an account may get a task. Its name or its server's version can change
/// while Add Task reads, and that is no reason to refuse.
private struct IntentAccountAccess: Hashable {
    let id: AccountID
    let server: ServerAddress
    let userID: String?
    let encryptionEnabled: Bool?
    let isWithheld: Bool
    let status: AccountStatus

    init(_ stored: StoredAccount) {
        id = stored.id
        server = stored.account.server
        userID = stored.account.userID
        encryptionEnabled = stored.account.encryptionEnabled
        isWithheld = stored.isWithheldFromExtensions
        status = stored.status
    }
}
