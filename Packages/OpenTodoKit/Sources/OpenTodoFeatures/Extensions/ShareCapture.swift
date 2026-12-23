import Foundation
import Observation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

/// The app's side of the share sheet's destinations while several accounts are enrolled (issue
/// #60): "Default for New Tasks" (``WorkspaceViews/captureDefault``) and every other Inbox the
/// user can pick there, also of an account that is not open.
///
/// - **Offering them** (``start()``): the unencrypted accounts' Inboxes, by the names the app
///   shows, and the default go to the shared folder whenever an account, a workspace, a name or
///   the default changes, and when the app becomes active. With a single account, or only
///   encrypted ones, the file is taken away and the share sheet works as before.
/// - **Taking them in** (``takeIn(after:)``): a share for the open account goes the usual way.
///   One for another account is stored in that account's own database while it stays closed:
///   the file is checked first as for the combined lists, no credential is read and nothing is
///   sent. It syncs like any offline change once the user opens that account.
///
/// It never changes which account is open. While another one opens, nothing is stored for an
/// account that is not open, and ``takeIn(after:)`` returns only once an earlier run has ended:
/// the session waits for it (``AccountSession/prepareForServerChange``), so no database is
/// open twice.
@MainActor
public final class ShareCapture {
    private let container: SharedContainer
    private let session: AccountSession
    private let views: ServerViewStore
    private let name: @MainActor (StoredAccount) -> String

    private var isWatching = false
    private var isPublishing = false
    private var publishAgain = false
    /// Follows the open account's workspaces, on ``followed``.
    private var workspaces: Task<Void, Never>?
    private weak var followed: AnyObject?

    private var running: Task<Void, Never>?
    private var runAgain = false
    /// The latest intake of an open account (``takeIn(after:)``).
    private var openAccountIntake: ExtensionCommandIntake?
    /// The latest intake for an account that was not open. The next one for an account that
    /// opens waits for it, as it may be the same account's.
    public private(set) var lastIntake: ExtensionCommandIntake?

    /// - Parameters:
    ///   - container: the shared folder.
    ///   - views: holds the user's "Default for New Tasks".
    ///   - name: the account's name on this device, as the app shows it.
    public init(
        container: SharedContainer, session: AccountSession, views: ServerViewStore,
        name: @escaping @MainActor (StoredAccount) -> String
    ) {
        self.container = container
        self.session = session
        self.views = views
        self.name = name
    }

    // MARK: - Offering the destinations

    /// Publishes the destinations, now and after every change.
    public func start() {
        guard !isWatching else { return }
        isWatching = true
        watch()
        refresh()
    }

    /// Publishes the destinations as they are now, also when the last write failed.
    public func refresh() {
        followWorkspaces()
        Task { await publish() }
    }

    /// ``refresh()``, returning once the file is written.
    func publish() async {
        guard !isPublishing else {
            publishAgain = true
            return
        }
        isPublishing = true
        repeat {
            publishAgain = false
            let update = await session.shareChoices(
                default: views.views.captureDefault, isDefaultKnown: views.isAvailable, name: name)
            // Read before the default changed: once more.
            guard !publishAgain else { continue }
            // No suspension since the session was looked at. A write that fails is tried again
            // when the app becomes active.
            switch update {
            case .unchanged: break
            case .withdrawn: _ = try? container.publishShareChoices(nil)
            case let .offered(choices): _ = try? container.publishShareChoices(choices)
            }
        } while publishAgain
        isPublishing = false
    }

    /// Everything the destinations depend on, except the workspaces (``followWorkspaces()``).
    private func watch() {
        withObservationTracking {
            _ = session.repository as AnyObject?
            _ = (session.account, session.isChangingServer, session.isInTransition, session.isOpeningDatabase)
            _ = (views.views.captureDefault, views.isAvailable)
            for account in session.enrolledAccounts { _ = name(account) }
        } onChange: { [weak self] in
            // Called before the change; the task runs after it.
            Task { @MainActor in
                self?.watch()
                self?.refresh()
            }
        }
    }

    private func followWorkspaces() {
        let repository = session.enrolledAccounts.count > 1 ? session.repository : nil
        if let repository, followed === repository as AnyObject { return }
        workspaces?.cancel()
        workspaces = nil
        followed = repository as AnyObject?
        guard let updates = repository?.workspaces() else { return }
        workspaces = Task { [weak self] in
            for await _ in updates { await self?.publish() }
        }
    }

    // MARK: - Taking them in

    /// Stores the shares saved for accounts that are not open. Returns once they are stored, or
    /// left in the queue for a later run or the account's return; also once a run that was
    /// already on its way has ended.
    ///
    /// - Parameter openAccount: the latest intake of an open account, closed or not. One of the
    ///   accounts may have been open until just now, and its intake finishes first.
    public func takeIn(after openAccount: ExtensionCommandIntake?) async {
        openAccountIntake = openAccount
        if let running {
            runAgain = true
            await running.value
            return
        }
        let task = Task {
            repeat {
                runAgain = false
                await pass()
            } while runAgain
            // No suspension from the last check to here: a later call starts a new run.
            running = nil
        }
        running = task
        await task.value
    }

    private func pass() async {
        let enrolled = session.enrolledAccounts
        guard enrolled.contains(where: { session.closedShareAccount($0) != nil }) else { return }
        let waiting = await Self.accounts(waitingIn: container)
        guard !waiting.isEmpty else { return }
        for stored in enrolled where waiting.contains(stored.id.rawValue) {
            guard let closed = session.closedShareAccount(stored), !container.isRetired(stored.id.rawValue) else {
                continue
            }
            await takeIn(for: closed)
        }
    }

    private func takeIn(for closed: ClosedShareAccount) async {
        let stored = closed.account
        // The account, its user and its schema are checked read-only before anything is opened for
        // writing: an account that has to be migrated or unlocked waits until it is open.
        guard await CombinedServer.inboxes(of: closed)?.isUnavailable == false,
            session.closedShareAccount(stored) != nil,
            let repository = await Self.open(closed)
        else { return }
        // Asked again before each share: the account may be opening or gone by then.
        let session = session
        let intake = ExtensionCommandIntake(
            container: container, accountID: stored.id.rawValue, repository: repository,
            ledgerFile: closed.folder.extensionCommandLedger, after: openAccountIntake,
            whileClosed: { [weak session] in session?.closedShareAccount(stored) != nil })
        lastIntake = intake
        await intake.takeIn()
        intake.close()
        try? await repository.closeForUpgrade()
    }

    /// The accounts with a share that was saved to a picked Inbox.
    private nonisolated static func accounts(waitingIn container: SharedContainer) async -> Set<String> {
        Set(container.queuedCommands().filter(\.isBoundShare).map(\.accountID))
    }

    private nonisolated static func open(_ closed: ClosedShareAccount) async -> LiveRepository? {
        try? LiveRepository.openForShares(databaseAt: closed.folder.database, user: closed.user)
    }
}
