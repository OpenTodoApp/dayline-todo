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
///   the default changes, and when the app becomes active. With a single account and no default,
///   or only encrypted ones, the file is taken away and the share sheet works as before. A lost
///   default (``ServerViewStore/lostCaptureDefault``) keeps it, also with a single account left:
///   the user picks, and no other Inbox takes its place. An account that turns out to be
///   encrypted loses its destinations and its list in the folder at once, whatever its database or
///   a publication waits for.
/// - **Taking them in** (``takeIn(after:)``): a share for the open account goes the usual way.
///   One for another account is stored in that account's own database while it stays closed:
///   the file is checked first as for the combined lists. The account shares a repository
///   with timed reminders and capture intents until the next account switch. What was stored is
///   sent by that account's own engine. For a workspace other than the default one that account's
///   server is asked first whether it is still there, for a limited time and only while a share
///   waits for it (``AccountSession/hasCurrentWorkspaces(_:)``). Without an answer the share
///   stays queued.
///
/// Every run first moves what an earlier version left waiting in the shared folder, for any
/// account on this device, to where a return to 1.0 can't delete it (issue #61).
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
    private let send: @MainActor (IntentTarget) -> Void
    private let reloadWidgets: @MainActor () -> Void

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
    ///   - send: starts sending what was just stored for an account that is not open, and returns
    ///     at once. The app asks for background time first.
    ///   - reloadWidgets: an encrypted account's list left the folder: the widgets are to read it
    ///     again. Called within ``start()`` and ``refresh()``.
    public init(
        container: SharedContainer, session: AccountSession, views: ServerViewStore,
        name: @escaping @MainActor (StoredAccount) -> String,
        send: (@MainActor (IntentTarget) -> Void)? = nil, reloadWidgets: @escaping @MainActor () -> Void = {}
    ) {
        self.send =
            send ?? { [weak session] target in
                Task { await session?.sendInactiveCapture(target) }
            }
        self.container = container
        self.session = session
        self.views = views
        self.name = name
        self.reloadWidgets = reloadWidgets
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
        // First, and never behind a publication that waits for a database. The session does the same
        // when it learns of the encryption; this covers a launch and a write that failed.
        session.withholdEncryptedAccounts(in: container)
        if session.takeWidgetReload() { reloadWidgets() }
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
            let update = await session.shareChoices(default: IntentCaptureDefault(views), name: name)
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
            _ = (views.views.captureDefault, views.lostCaptureDefault, views.isAvailable)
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
        let isOffered = session.enrolledAccounts.count > 1 || IntentCaptureDefault(views) != .ask
        let repository = isOffered ? session.repository : nil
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
        await secureWaitingCommands()
        let enrolled = session.enrolledAccounts
        guard enrolled.contains(where: { session.closedShareAccount($0) != nil }) else { return }
        let waiting = await Self.destinations(waitingIn: container)
        guard !waiting.isEmpty else { return }
        for stored in enrolled {
            guard let destinations = waiting[stored.id.rawValue], let closed = session.closedShareAccount(stored),
                !container.isRetired(stored.id.rawValue)
            else { continue }
            await takeIn(for: closed, savedTo: destinations)
        }
    }

    /// Takes what still waits, for the open account too, out of the reach of 1.0 (issue #61,
    /// ``SharedContainer/secureWaitingCommands(of:)``). An account list that can't be read says
    /// nothing about whose commands may stay.
    private func secureWaitingCommands() async {
        guard let enrolled = session.integrationAccounts?.enrolled else { return }
        await Self.secureWaitingCommands(of: Set(enrolled), in: container)
    }

    private nonisolated static func secureWaitingCommands(
        of enrolled: Set<String>, in container: SharedContainer
    ) async {
        container.secureWaitingCommands(of: enrolled)
    }

    /// Once the last account signed out nobody can take in what still waits, as at a launch while
    /// signed out. Its own commands are gone by then. What is left belongs to an account that was
    /// never on the list here, made by signing in on 1.0 (issue #61). Its data goes with the last
    /// sign-out too (``AccountManager/removeUnsavedSignIns()``).
    ///
    /// Not while the account list can't be read: the end of a sign-in that is only in memory says
    /// nothing about the stored accounts. There is no suspension after the look at the list, so
    /// nobody can sign in before the removal.
    public func clearAfterLastSignOut() {
        guard session.integrationAccounts?.enrolled.isEmpty == true else { return }
        container.removeAllCommands()
    }

    private func takeIn(for closed: ClosedShareAccount, savedTo destinations: Set<WorkspaceID?>) async {
        let stored = closed.account
        // The account, its user and its schema are checked read-only before anything is opened for
        // writing: an account that has to be migrated or unlocked waits until it is open.
        guard let server = await CombinedServer.inboxes(of: closed), !server.isUnavailable,
            session.closedShareAccount(stored) != nil
        else { return }
        let session = session
        // Before the database takes a write, which would hold up its closing.
        var isCurrent = false
        if server.sources.contains(where: { $0.workspace?.isDefault == false && destinations.contains($0.id.value) }) {
            isCurrent = await session.hasCurrentWorkspaces(stored)
            // The share sheet offers what the server has now.
            if isCurrent { refresh() }
        }
        let confirmed = isCurrent
        let changed = try? await session.withInactiveRepository(for: stored) { repository -> IntentTarget? in
            guard session.closedShareAccount(stored) != nil else { return nil }
            let intake = ExtensionCommandIntake(
                container: container, accountID: stored.id.rawValue, repository: repository,
                ledgerFile: closed.folder.extensionCommandLedger, after: openAccountIntake,
                whileClosed: { [weak session] in session?.closedShareAccount(stored) != nil },
                checkWorkspaces: { confirmed })
            lastIntake = intake
            let report = await intake.takeIn()
            intake.close()
            return report.hasChanges ? IntentTarget(repository: repository, owner: .account(stored.id)) : nil
        }
        // Also right before a switch, which waits for the shares but never for a server: the switch
        // ends the exchange, and what was not sent stays in the outbox.
        if let changed { send(changed) }
    }

    /// The picked Inboxes that a share waits for, by account.
    private nonisolated static func destinations(
        waitingIn container: SharedContainer
    ) async -> [String: Set<WorkspaceID?>] {
        Dictionary(grouping: container.queuedCommands().filter(\.isBoundShare), by: \.accountID)
            .mapValues { Set($0.map { $0.destination?.workspaceID }) }
    }

    /// For the intake of the open `account` (``ExtensionCommandIntake``): brings its list of
    /// workspaces up to date, for a limited time.
    public func checkWorkspaces(of account: String) async -> Bool {
        guard let stored = session.enrolledAccounts.first(where: { $0.id.rawValue == account }) else { return false }
        return await session.hasCurrentWorkspaces(stored)
    }
}
