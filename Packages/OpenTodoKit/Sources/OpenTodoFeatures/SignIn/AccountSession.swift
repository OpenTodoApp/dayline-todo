import Foundation
import Observation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

/// A repository opened for an account, with where its sync triggers go. Inside the package
/// only: the app works with ``Repository`` and never sees the API client or the sync engine.
package struct OpenedRepository: Sendable {
    package var repository: any Repository
    /// The repository's sync engine, for the session's ``SyncScheduler``; `nil` for a
    /// repository that does not sync (tests).
    package var sync: SyncTarget?
    /// The account's live-updates stream, for the session's ``LiveUpdates``; `nil` when
    /// there is none (tests).
    package var live: LiveUpdatesSource?
    /// The account's OpenTodo user ID as the repository knows it now: the one it was opened
    /// with, or the one it learned from the server while the credentials worked (issue
    /// #159). The session records it with the account (``AccountManager/confirmIdentity(of:userID:)``),
    /// so a profile stored without one can prove who it is at its next sign-in (security
    /// review S18). `nil` when the repository learns none (tests).
    package var userID: (@Sendable () -> String?)?
    /// Ends what was opened beside the repository before the account's data is deleted or
    /// another account opens (issue #81: an encrypted session's transport and its key).
    /// The session calls it once, also for a database whose opening it no longer wants.
    /// `nil` for ordinary sessions.
    package var close: (@Sendable () async -> Void)?
    #if canImport(CryptoKit) && canImport(CommonCrypto)
    /// The account's encrypted session (``EncryptedSessionOptIn``); `nil` for ordinary ones.
    var encryptedSession: EncryptedSessionTransport?
    var disclosurePrompt: SharedDisclosurePrompt?
    #endif

    package init(
        repository: any Repository, sync: SyncTarget? = nil, live: LiveUpdatesSource? = nil,
        userID: (@Sendable () -> String?)? = nil, close: (@Sendable () async -> Void)? = nil
    ) {
        self.repository = repository
        self.sync = sync
        self.live = live
        self.userID = userID
        self.close = close
    }

    /// Opens the account's ``LiveRepository`` on its SQLite store, with its live-updates
    /// stream through the same client. `userID` is the account's ID on the server
    /// (``SignedInAccount/userID``), for its assignments (issue #159); `nil` when unknown.
    package static func live(databaseAt url: URL, client: OpenTodoClient, userID: String? = nil) throws
        -> OpenedRepository
    {
        let repository = try LiveRepository.open(
            databaseAt: url, client: client.requiringOrdinaryAccount(userID: userID),
            userID: userID.flatMap { $0.isEmpty ? nil : UserID($0) })
        return OpenedRepository(
            repository: repository, sync: .live(repository),
            live: .live(client: client, engine: repository.syncEngine),
            userID: { repository.userID?.rawValue })
    }
}

/// The live app's account wiring (WP-21): the stored account, its repository, the
/// sign-in gate and what connects them.
///
/// - **Launch:** with a stored account, its ``LiveRepository`` is opened with the stored
///   credentials (away from the main actor, ``isOpeningDatabase``) and sync starts (``sync``: `.launch`, then the foreground, network and poll
///   triggers); without one, the gate shows the sign-in flow on the live ``SignInService``.
/// - **Sign-in:** the result is stored (``AccountManager/store(_:)``) and the repository
///   opened. A new token for the same account keeps its repository and resends what failed.
///   "The same account" needs the same confirmed OpenTodo user ID on both sides (security
///   review S18); the ID a repository learned from the server is recorded with its account
///   as soon as the session sees it.
/// - **Live updates:** while the repository is open, ``live`` keeps its live-updates
///   stream (``LiveUpdates``); the app says when it wants it (``LiveUpdates/setEnabled(_:)``).
///   Sign-out and an account switch close the stream with the repository.
/// - **Credential stopped working:** the repository's status reports an error that needs
///   a sign-in (an `accessExpired` from sync, for example). The account is marked, the
///   transport is paused (no request leaves the device; sync and background work stop),
///   the sync triggers and the 30 s poll pause (``SyncScheduler/setPaused(_:)``, issue
///   #139), the live-updates stream closes, and the gate shows "Sign in again". Drafts
///   and the outbox stay.
/// - **Signed in again:** the transport and the triggers resume and the failed changes
///   are sent again (`retryFailed()`).
/// - **Another account** (issue #154, D7: one account per device): when the token flow of
///   "Sign in again" returns another OpenTodo user, or one that nothing confirms to be the
///   same (``SignInGateModel/AccountSwitchRequest/identityIsUnconfirmed``), the gate asks first, with the old
///   account's unsent changes (``UnsentChanges``). After the user confirms, the old account
///   is signed out as below (its credentials, Access web data and data folder deleted, its
///   notifications and Watch link following ``onRepositoryChange``), then the new one is
///   stored and opened. Cancelling changes nothing.
/// - **Sign-out** (after the gate's warning about unsent changes): the sign-out is put on
///   record first (``AccountManager/beginSignOut(_:)``, written before the gate's
///   confirmation returns), sync stops (no more triggers, the engine's scheduled runs
///   cancelled), the repository is closed, and the account's credentials, Access web data
///   and local data are deleted. The local data is the account's ``AccountDataFolder``: the
///   database, the Quick Add draft, the Mac's Quick Entry draft, unsaved task edits and the
///   iPhone's ledger of Watch commands. What could not be deleted is tried again at the next launch and before
///   the next account is stored (security review S02).
/// - **One transition at a time:** a sign-in that finishes while a sign-out's deletion
///   still runs waits for it, so the deletion can never reach the new account.
/// - **Unavailable account store** (security review S03): when the account list could not
///   be read at launch, no account is shown and ``storageProblem`` says so from the start.
///   It is read again without the user (``recoverSignIn()``: the app calls it when it
///   becomes active and when the device is unlocked), and once more before a sign-in is
///   stored; the stored account then opens as at launch (issue #387).
/// - **Unreadable Keychain** (issue #387): the account stays signed in and active, its
///   clients send nothing, and ``storageNotice`` says so until the credentials can be read
///   (``recoverSignIn()``, the notice's Retry, or the next request by itself).
/// - **Stored "token rejected"**: checked once per launch with the server
///   (``AccountManager/recheckRejectedToken(_:)``); a token that works ends "Sign in again".
/// - **Opening the database:** opening migrates it, which takes as long as the database is
///   large, so the app's session does it away from the main actor. Until it is open the
///   account shows, ``repository`` is `nil` and ``isOpeningDatabase`` is `true`: neither an
///   empty account nor a signed-out one. A sign-out or an account switch meanwhile discards
///   what is being opened, and deletes the account's data only after that try has ended, so
///   nothing is created in a folder that is being deleted. ``waitUntilOpened()`` is for work
///   that the system started the app for.
/// - **Unavailable database** (issue #28): when the account's database cannot be opened or
///   migrated, or was written by a newer version of the app, the account stays signed in,
///   ``repository`` stays `nil` and ``databaseUnavailable`` says which it is, with the
///   unsent changes where they could be counted. That is never an empty account: the
///   database is left as it is, and nothing is deleted, replaced or reset. It is opened
///   again by the notice's Retry (``retryDatabase()``) and with ``recoverSignIn()``.
///
/// Everything that must follow the account (App Intents, Quick Add's and Quick Entry's
/// drafts, the Watch link) listens to ``onRepositoryChange`` and reads ``repository``,
/// ``dataFolder``, ``quickAddDraftStore`` and ``quickEntryDraftStore`` there (issue #123).
/// They always change together: an account switch reports `nil` (the old account closed),
/// then the new repository.
@Observable
@MainActor
public final class AccountSession {
    /// Opens the repository of an account with its API client, at once and on the main actor.
    package typealias OpenRepository =
        @MainActor (StoredAccount, OpenTodoClient, URL?) throws -> OpenedRepository
    /// Opens it away from the main actor, where a migration can take its time.
    package typealias OpenRepositoryInBackground =
        @Sendable (StoredAccount, OpenTodoClient, URL?) async throws -> OpenedRepository

    private enum Opener {
        case atOnce(OpenRepository)
        case inBackground(OpenRepositoryInBackground)
    }

    /// One try to open an account's database in the background. Only the session's current
    /// one may become its repository; an older one is dropped when it ends.
    private final class Opening {
        var task: Task<Void, Never>?
    }

    /// What still works on a closed account's data: its sync engine, or a database that is
    /// still being opened. ``finish()`` returns when the data can be deleted.
    private struct ClosedAccount {
        var sync: SyncTarget?
        var opening: Task<Void, Never>?
        /// ``OpenedRepository/close``: first, so no exchange of the closed session goes on.
        var closeOpened: (@Sendable () async -> Void)?

        func finish() async {
            await closeOpened?()
            await opening?.value
            await sync?.cancelScheduledRuns()
        }
    }

    public let gate: SignInGateModel
    /// The current account's repository; `nil` while signed out.
    public private(set) var repository: (any Repository)?
    /// The folder of the open account's local data; `nil` while no repository is open (or
    /// without a data directory, in tests).
    public private(set) var dataFolder: AccountDataFolder?
    /// The open account's Quick Add draft: a file in ``dataFolder`` (in memory without one,
    /// and always in memory while ``contentExposure`` is restricted: ``AccountDrafts``).
    /// Closed, and so no longer read or written, when the repository closes; `nil` while
    /// signed out.
    public private(set) var quickAddDraftStore: AccountQuickAddDraftStore?
    /// The open account's draft of the Mac's Quick Entry panel: a file of its own in
    /// ``dataFolder`` (in memory without one), opened and closed with ``quickAddDraftStore``,
    /// so a draft typed there is deleted at sign-out and never reaches another account.
    public private(set) var quickEntryDraftStore: AccountQuickAddDraftStore?
    /// The open account's unsaved task edits: a file in ``dataFolder`` (in memory without
    /// one, or while ``contentExposure`` is restricted), opened and closed with the
    /// repository like the other drafts.
    public private(set) var taskEditDrafts: TaskEditDraftStore?
    /// The account the UI shows.
    public private(set) var account: StoredAccount?
    /// Whether the widgets, extensions and other system surfaces may read and show the
    /// account's content. Read this before publishing a changed repository, including
    /// on reauthentication. Debug isolation applies to the whole launch.
    public var contentExposure: AccountContentExposure {
        account?.account.encryptionEnabled == true ? .restricted : launchExposure
    }
    private let launchExposure: AccountContentExposure
    /// Where the open account's encrypted session stands (issue #81); `nil` for
    /// ordinary sessions and while no repository is open.
    public private(set) var encryptedSessionStatus: EncryptedSessionStatus?
    #if canImport(CryptoKit) && canImport(CommonCrypto)
    public private(set) var disclosurePrompt: SharedDisclosurePrompt?
    /// Presentation identity only. No account data is displayed in the paused banner.
    public private(set) var blockedEditID: UUID?
    #endif
    @ObservationIgnored private var encryptedStatusObservation: Task<Void, Never>?
    /// Set when the Keychain or the account list could not be written at sign-in: the
    /// account works for this launch only. Also `.registry` while the account list could
    /// not be read (security review S03).
    public private(set) var storageProblem: AccountStorageError?
    /// What the status banner says about the device's storage, if anything
    /// (``storageNotice(problem:isStoreAvailable:hasAccount:hasUnfinishedSignOut:)``). The
    /// gate carries the same value to the views (``SignInGateModel/storageNotice``), and its
    /// "Retry" is ``retryStorage()``.
    public private(set) var storageNotice: StorageNotice?
    /// Why the signed-in account's database cannot be used, while it cannot (issue #28):
    /// ``repository`` is `nil` then, and the app shows this instead of the account's
    /// content. The gate carries the same value to the views
    /// (``SignInGateModel/databaseUnavailable``), and its "Retry" is ``retryDatabase()``.
    public private(set) var databaseUnavailable: DatabaseUnavailable?
    /// `true` while the signed-in account's database is being opened or migrated:
    /// ``repository`` is `nil` then, and the app shows that it is opening. The gate carries
    /// the same value to the views (``SignInGateModel/isOpeningDatabase``).
    public private(set) var isOpeningDatabase = false
    /// The account's sync triggers; attached to the repository while one is open.
    public var sync: SyncScheduler { channels.sync }
    /// The account's live-updates stream; attached while a repository is open.
    public var live: LiveUpdates { channels.live }
    /// Called with the new repository whenever ``repository`` becomes another one (opened
    /// at sign-in, closed at sign-out or before another account opens), so the app
    /// re-registers what uses it. ``dataFolder``, ``quickAddDraftStore`` and
    /// ``quickEntryDraftStore`` are already set for the new state when it is called.
    @ObservationIgnored public var onRepositoryChange: (@MainActor ((any Repository)?) -> Void)?
    /// The App Group folder the live app shares with its extensions
    /// (``AppLaunchMode/sharesDataWithExtensions``), set once at launch: the sign-out and
    /// account-switch questions count what the Share extension and the widgets saved there
    /// for the signed-in account and the app has not taken in, also while its database is not
    /// open, and confirming retires the account there (``ExtensionSaves``, audit 1). `nil` in
    /// tests and on fixture data.
    @ObservationIgnored public var extensionContainer: SharedContainer?

    private let manager: AccountManager
    private let channels: AccountSyncChannels
    private let opener: Opener
    @ObservationIgnored private var opening: Opening?
    /// Failed changes are to be sent again, asked for while the database was opening.
    @ObservationIgnored private var retriesFailedWhenOpened = false
    private var running: AccountSyncSession?
    private var opened: OpenedRepository? { running?.opened }
    /// The sign-out or account switch whose background part still runs; the next
    /// transition waits for it.
    @ObservationIgnored private var transition: Task<Void, Never>?
    @ObservationIgnored private var pendingTransitions = 0
    /// Counts the gate's sign-outs, so a sign-in that waited for a transition knows whether
    /// it is still wanted.
    @ObservationIgnored private var signOutCount = 0
    /// Why the open account's credentials cannot be read from the Keychain, while they
    /// cannot (issue #387).
    private var credentialsProblem: CredentialStoreError?
    /// Whether this launch still has to ask the server about a stored "token rejected".
    @ObservationIgnored private var recheckIsDue = false
    /// The check that runs now; a second caller waits for it instead of asking twice.
    @ObservationIgnored private var recheck: Task<Void, Never>?

    /// - Parameters:
    ///   - manager: the stored accounts and their credentials.
    ///   - signInService: the live sign-in.
    ///   - transport: the network for the repositories' clients; paused while the account
    ///     needs a new sign-in.
    ///   - defaultServer: the pre-filled server address of a first sign-in.
    ///   - sync: the sync triggers; a new ``SyncScheduler`` by default.
    ///   - live: the live-updates stream; a new ``LiveUpdates`` on `sync` by default.
    ///   - openRepository: opens an account's repository at once, on the main actor (tests;
    ///     the app's session is ``openingInBackground(manager:signInService:transport:defaultServer:sync:live:_:)``).
    package convenience init(
        manager: AccountManager,
        signInService: any SignInService,
        transport: PausableTransport,
        defaultServer: String = "",
        sync: SyncScheduler? = nil,
        live: LiveUpdates? = nil,
        contentExposure: AccountContentExposure = .allowed,
        openRepository: @escaping OpenRepository
    ) {
        self.init(
            manager: manager, signInService: signInService, transport: transport, defaultServer: defaultServer,
            sync: sync, live: live, contentExposure: contentExposure, opener: .atOnce(openRepository))
    }

    /// The app's session: `open` opens and migrates an account's database away
    /// from the main actor (``OpenedRepository/live(databaseAt:client:userID:)``), so a launch
    /// never waits for it.
    package static func openingInBackground(
        manager: AccountManager,
        signInService: any SignInService,
        transport: PausableTransport,
        defaultServer: String = "",
        sync: SyncScheduler? = nil,
        live: LiveUpdates? = nil,
        contentExposure: AccountContentExposure = .allowed,
        _ open: @escaping OpenRepositoryInBackground
    ) -> AccountSession {
        AccountSession(
            manager: manager, signInService: signInService, transport: transport, defaultServer: defaultServer,
            sync: sync, live: live, contentExposure: contentExposure, opener: .inBackground(open))
    }

    private init(
        manager: AccountManager, signInService: any SignInService, transport: PausableTransport,
        defaultServer: String, sync: SyncScheduler?, live: LiveUpdates?, contentExposure: AccountContentExposure,
        opener: Opener
    ) {
        channels = AccountSyncChannels(transport: transport, sync: sync ?? SyncScheduler(), live: live)
        self.manager = manager
        self.opener = opener
        self.launchExposure = contentExposure
        let current = manager.currentAccount
        account = current
        if !manager.isStoreAvailable { storageProblem = .registry }
        gate = SignInGateModel(
            account: current?.account,
            signInAgainReason: current?.status,
            makeSignIn: { SignInModel(service: signInService, defaultServer: defaultServer) },
            makeSignInAgain: { account in
                SignInModel(service: signInService, defaultServer: account.server.signInText)
            })
        gate.onSignedIn = { [weak self] result in self?.signedIn(result) }
        gate.onSignedOut = { [weak self] _ in self?.signOut() }
        gate.onSignInAgain = { [weak self] (freshSession: Bool) async throws(AppError) -> Bool in
            guard let self else { return false }
            return try await self.reauthenticateAccess(freshSession: freshSession)
        }
        gate.isAnotherAccount = { [weak self] result in
            self?.recordLearnedIdentity()
            return manager.isAnotherAccount(result)
        }
        gate.hasUnconfirmedIdentity = { result in manager.hasUnconfirmedIdentity(result) }
        gate.onRetryStorage = { [weak self] in await self?.retryStorage() }
        gate.onRetryDatabase = { [weak self] in
            self?.retryDatabase()
            await self?.waitUntilOpened()
        }
        gate.signInDiagnostics = { [weak self] in self?.signInDiagnostics ?? SettingsDiagnostics.SignIn() }
        refreshStorageNotice()
        gate.unsentChangeCount = { [weak self] in
            guard let self else { return 0 }
            await self.waitUntilOpened()
            // Without a repository, only what the unavailable database itself reported.
            guard let repository = self.repository else { return self.databaseUnavailable?.unsentChangeCount ?? 0 }
            return await UnsentChanges.count(in: repository)
        }
        // What the task details could not save goes with the account's data too (audit B-6).
        gate.unsavedEditCount = { [weak self] in
            guard let drafts = self?.taskEditDrafts else { return 0 }
            return drafts.unsavedEditCount
        }
        // And what the extensions saved for it that is not taken in yet (audit 1).
        gate.extensionSaves = { [weak self] in self?.extensionSaves }
        if let current {
            if let error = current.status.error { channels.pause(because: error) }
            open(current)
            recheckIsDue = current.status == .tokenRejected
            if recheckIsDue { Task { [weak self] in await self?.recheckRejectedToken() } }
        }
    }

    // MARK: - Transitions

    // MARK: - Storage notice

    /// Which storage problem the banner names, the most pressing first:
    /// - a build signed without the Keychain's entitlements (security review S10);
    /// - an account list that could not be read (S03): "couldn't be loaded" while no
    ///   account shows, "couldn't be saved" for a sign-in made meanwhile, which lives in
    ///   memory only;
    /// - a sign-in the Keychain or the list refused to keep;
    /// - a signed-out account whose data could not be deleted yet (S02).
    /// - an account whose credentials the Keychain cannot hand out right now (issue
    ///   #387), below a sign-in that is not saved: that one lives in memory and needs none.
    public nonisolated static func storageNotice(
        problem: AccountStorageError?, isStoreAvailable: Bool, hasAccount: Bool, hasUnfinishedSignOut: Bool,
        unreadableCredentials: CredentialStoreError? = nil
    ) -> StorageNotice? {
        if problem?.isSigningProblem == true || unreadableCredentials?.isMissingEntitlement == true {
            return .signingProblem
        }
        if !isStoreAvailable { return hasAccount ? .signInNotSaved : .storeUnavailable }
        if problem != nil { return .signInNotSaved }
        if hasAccount, unreadableCredentials != nil { return .credentialsUnavailable }
        return hasUnfinishedSignOut ? .signOutUnfinished : nil
    }

    private func refreshStorageNotice() {
        let notice = Self.storageNotice(
            problem: storageProblem, isStoreAvailable: manager.isStoreAvailable, hasAccount: account != nil,
            hasUnfinishedSignOut: manager.hasUnfinishedSignOut, unreadableCredentials: credentialsProblem)
        if notice != storageNotice { storageNotice = notice }
        if gate.storageNotice != notice { gate.storageNotice = notice }
    }

    /// "Retry" on the storage notice.
    /// - An account list that could not be read is read again
    ///   (``AccountManager/reloadStore()``); the stored account, if there is one, then opens
    ///   as at launch.
    /// - A sign-out that is not finished is tried again
    ///   (``AccountManager/finishPendingSignOuts()``), after whatever transition still runs.
    /// - Credentials that could not be read are read again
    ///   (``AccountManager/retryCredentials(for:)``); sync then runs as the user's own
    ///   request, also while the server's `Retry-After` lasts.
    /// Nothing else can be retried.
    public func retryStorage() async {
        switch storageNotice {
        case .storeUnavailable:
            reloadStore()
        case .credentialsUnavailable:
            retryCredentials(manual: true)
        case .signOutUnfinished:
            let manager = manager
            enqueue { await manager.finishPendingSignOuts() }
            await transition?.value
            refreshStorageNotice()
        case .signingProblem, .signInNotSaved, nil:
            break
        }
    }

    /// The signed-in account's saves in ``extensionContainer``, whether or not its database
    /// is open; `nil` without a container or an account.
    var extensionSaves: ExtensionSaves? {
        guard contentExposure == .allowed, let extensionContainer, let account else { return nil }
        return ExtensionSaves(
            container: extensionContainer, accountID: account.id.rawValue,
            ledgerFile: manager.dataFolder(for: account.id)?.extensionCommandLedger)
    }

    /// `true` while no account shows only because the account list could not be read
    /// (issue #387): nobody signed out. The app then takes nothing of the stored account
    /// away (its notifications, the widgets' state, the extensions' queue, the Watch's
    /// copy); they follow the account again when the list is read and it opens.
    public var isWaitingForAccountStore: Bool { account == nil && !manager.isStoreAvailable }

    /// `true` while no repository is open although nobody signed out: the account list could
    /// not be read (``isWaitingForAccountStore``), the database is still being opened
    /// (``isOpeningDatabase``) or cannot be used (``databaseUnavailable``). What follows the
    /// account outside the windows keeps what it has until this is over.
    public var isAccountDataPending: Bool {
        isWaitingForAccountStore || isOpeningDatabase || databaseUnavailable != nil
    }

    /// Returns once no database is being opened: ``repository`` or ``databaseUnavailable``
    /// then says what came of it. For work the app was started for (an App Intent, a
    /// notification's button, a background refresh), which must not take a database that is
    /// still opening for a signed-out app. Returns at once when nothing is being opened.
    public func waitUntilOpened() async {
        while let task = opening?.task { await task.value }
    }

    /// What the device keeps of the sign-in, for Settings › Copy Diagnostics: no secret.
    public var signInDiagnostics: SettingsDiagnostics.SignIn {
        SettingsDiagnostics.SignIn(
            storageNotice: storageNotice, isStoreAvailable: manager.isStoreAvailable,
            keychainError: manager.lastCredentialError,
            statusChange: account.flatMap { account in manager.accounts.first { $0.id == account.id }?.statusChange })
    }

    /// Tries again what a launch could not do, without the user (issue #387). The app
    /// calls it whenever it becomes active and when the device's protected data becomes
    /// available (the first unlock after a restart); it costs nothing when nothing is
    /// wrong.
    /// - An account list that could not be read is read again; the stored account opens.
    /// - A database that could not be used is opened again (issue #28).
    /// - Credentials the Keychain could not hand out are read again; sync runs as a run the
    ///   app starts itself (`manual: false`), which sends nothing while the server's
    ///   `Retry-After` lasts (owner decision of 2026-12-17).
    /// - A stored "token rejected" is checked with the server, until one check in this
    ///   launch got an answer about the token.
    public func recoverSignIn() async {
        // An account that this call opened has just tried its database.
        if !reloadStore() { retryDatabase() }
        retryCredentials(manual: false)
        await recheckRejectedToken()
    }

    /// "Retry" on the database notice (issue #28): opens the signed-in account's database
    /// again, and only that one. When it opens, the account's repository, drafts and sync
    /// start as at launch and ``databaseUnavailable`` is `nil`; otherwise the notice says
    /// what is wrong now. Nothing is deleted or reset either way. Does nothing while the
    /// database is open or nobody is signed in.
    public func retryDatabase() {
        guard databaseUnavailable != nil, repository == nil, opening == nil, let account else { return }
        open(account)
    }

    /// Reads the account list again after a launch that could not, and opens the stored
    /// account as the launch would have.
    /// - Returns: whether a stored account was opened.
    @discardableResult
    private func reloadStore() -> Bool {
        guard account == nil, !manager.isStoreAvailable, manager.reloadStore() else { return false }
        storageProblem = nil
        defer { refreshStorageNotice() }
        guard let current = manager.currentAccount else { return false }
        account = current
        gate.restore(current.account, signInAgainReason: current.status)
        if let error = current.status.error { channels.pause(because: error) }
        open(current)
        recheckIsDue = current.status == .tokenRejected
        if recheckIsDue { Task { [weak self] in await self?.recheckRejectedToken() } }
        return true
    }

    /// Looks at whether the open account's credentials can be read, and keeps
    /// ``storageNotice`` in step.
    private func refreshCredentialsProblem() {
        let problem = account.flatMap { manager.credentialsProblem(for: $0.id) }
        guard problem != credentialsProblem else { return }
        credentialsProblem = problem
        refreshStorageNotice()
    }

    /// Reads the open account's credentials again when they could not be read; once they
    /// are known, the sync that could not run does.
    /// - Parameter manual: `true` for the notice's Retry, `false` when the app retries by
    ///   itself (``recoverSignIn()``); see ``SyncScheduler/refresh(manual:)``.
    private func retryCredentials(manual: Bool) {
        guard let account, credentialsProblem != nil || manager.credentialsProblem(for: account.id) != nil else {
            return
        }
        let known = manager.retryCredentials(for: account.id)
        refreshCredentialsProblem()
        guard known else { return }
        let sync = sync
        Task { await sync.refresh(manual: manual) }
    }

    /// Asks the server about a stored "token rejected" (``AccountManager/recheckRejectedToken(_:)``).
    /// A token that works makes the account active: the transport and the triggers resume,
    /// "Sign in again" goes, and the failed changes are sent again.
    private func recheckRejectedToken() async {
        if let recheck {
            await recheck.value
            return
        }
        guard recheckIsDue, let id = account?.id, account?.status == .tokenRejected else { return }
        let running = Task { [weak self] in
            guard let self else { return }
            await self.finishRecheck(of: id)
            self.recheck = nil
        }
        recheck = running
        await running.value
    }

    private func finishRecheck(of id: AccountID) async {
        let result = await manager.recheckRejectedToken(id)
        // Signed out, or signed in again, while the check ran.
        guard account?.id == id, account?.status == .tokenRejected else {
            recheckIsDue = false
            return
        }
        switch result {
        case .undecided:
            refreshCredentialsProblem()
        case .rejected:
            recheckIsDue = false
        case .accepted:
            recheckIsDue = false
            account?.status = .active
            channels.resume()
            gate.signedInAgain()
            retryFailedChanges()
        }
    }

    /// Whether a sign-out's or an account switch's background work still runs (tests).
    public var isInTransition: Bool { transition != nil }

    private func signedIn(_ result: SignInResult) {
        // A sign-out that is still deleting finishes first.
        guard transition == nil else {
            let generation = signOutCount
            enqueue { [weak self] in
                // Signed out again while it waited: the gate shows no account, so none is stored.
                guard let self, self.signOutCount == generation else { return }
                self.finishSignIn(result)
            }
            return
        }
        finishSignIn(result)
    }

    private func finishSignIn(_ result: SignInResult) {
        // The account list may be readable by now (the device is unlocked): the stored
        // account turns up before anything is stored in memory only (issue #387). The same
        // user's new sign-in then renews it below. Another one never replaces an account
        // the user was not asked about: the stored account shows instead, with its data and
        // unsent changes, and signing out of it has its own warning.
        if reloadStore(), let current = account, manager.isAnotherAccount(result) {
            gate.show(current.account, signInAgainReason: current.status)
            return
        }
        recordLearnedIdentity()
        if let current = account, manager.isAnotherAccount(result) {
            replace(current, with: result)
        } else {
            store(result)
        }
    }

    /// The user confirmed the gate's question: another account replaces `old`. `old` is
    /// signed out completely (on record first, then sync stopped, repository closed,
    /// credentials, Access web data and local data deleted) before the new account is
    /// stored and opened.
    private func replace(_ old: StoredAccount, with result: SignInResult) {
        manager.beginSignOut(old.id)
        let stopping = close()
        account = nil
        storageProblem = manager.isStoreAvailable ? nil : .registry
        refreshStorageNotice()
        let manager = manager
        enqueue { [weak self] in
            await stopping.finish()
            await manager.finishPendingSignOuts()
            self?.store(result)
        }
    }

    /// Runs `work` after the transition that is still running, if any.
    private func enqueue(_ work: @escaping @MainActor () async -> Void) {
        let previous = transition
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await work()
            // Only the last one in the queue ends the transition.
            self?.transitionEnded()
        }
        transition = task
        pendingTransitions += 1
    }

    private func transitionEnded() {
        pendingTransitions -= 1
        if pendingTransitions == 0 { transition = nil }
        // A deletion that failed, or one that went through at last.
        refreshStorageNotice()
    }

    private func store(_ result: SignInResult) {
        // When the Keychain refuses, the account still works for this launch; the next
        // launch asks again.
        let (stored, problem) = manager.store(result)
        storageProblem = problem
        // The new credentials are in memory, whatever the Keychain said before.
        credentialsProblem = nil
        recheckIsDue = false
        channels.resume()
        defer { refreshStorageNotice() }
        if stored.id == account?.id, stored.account.encryptionEnabled == true,
            account?.account.encryptionEnabled != true, launchExposure == .allowed
        {
            // A reauthentication may report encryption enabled in the web app. Never
            // retry the ordinary outbox through the previous transport in that case.
            let ordinary = repository as? LiveRepository
            account = stored
            let stopping = close()
            enqueue { [weak self] in
                await stopping.finish()
                do {
                    try await ordinary?.closeForUpgrade()
                } catch {
                    if self?.account?.id == stored.id {
                        self?.setDatabaseUnavailable(DatabaseUnavailable(.openFailed))
                    }
                    return
                }
                guard self?.account?.id == stored.id else { return }
                self?.open(stored)
            }
            return
        }
        if stored.id == account?.id, opened != nil || opening != nil {
            // The client asks for the credentials with every request, so a database that is
            // still being opened for this account goes on with the new ones too.
            account = stored
            retryFailedChanges()
            return
        }
        if stored.id == account?.id, databaseUnavailable != nil {
            // The same account, whose database could not be used (issue #28): nobody signed
            // out, so nothing is closed or reported as gone. Its database is tried again.
            account = stored
            open(stored)
            return
        }
        let closed = close()
        Task { await closed.finish() }
        account = stored
        open(stored)
    }

    private func reauthenticateAccess(freshSession: Bool) async throws(AppError) -> Bool {
        guard let account else { return false }
        let signedIn: Bool
        do {
            signedIn = try await manager.reauthenticateAccess(account.id, freshSession: freshSession)
        } catch {
            if let status = manager.accounts.first(where: { $0.id == account.id })?.status {
                self.account?.status = status
            }
            throw error
        }
        guard signedIn else { return false }
        self.account?.status = .active
        refreshCredentialsProblem()
        channels.resume()
        retryFailedChanges()
        return true
    }

    /// Sends the account's failed changes again: now, or as soon as its database is open.
    private func retryFailedChanges() {
        if let repository = opened?.repository {
            Task { await repository.retryFailed() }
        } else if opening != nil {
            retriesFailedWhenOpened = true
        }
    }

    /// Puts the sign-out on record and closes the repository at once; stopping sync and
    /// deleting the account's data follow in the background.
    private func signOut() {
        signOutCount += 1
        guard let account else { return }
        // Written before the gate reports the sign-out: a launch from here on finishes the
        // deletion and never opens the account again.
        manager.beginSignOut(account.id)
        let stopping = close()
        self.account = nil
        storageProblem = manager.isStoreAvailable ? nil : .registry
        credentialsProblem = nil
        recheckIsDue = false
        refreshStorageNotice()
        channels.resume()
        let manager = manager
        enqueue {
            await stopping.finish()
            await manager.finishPendingSignOuts()
            // Nothing of a sign-in that could not be stored stays either.
            manager.removeUnsavedSignIns()
        }
    }

    /// Records the user ID the open repository learned with the account, once.
    private func recordLearnedIdentity() {
        guard let account, account.account.userID?.isEmpty != false, let userID = opened?.userID?(),
            let stored = manager.confirmIdentity(of: account.id, userID: userID)
        else { return }
        self.account = stored
    }

    // MARK: - Repository

    private func open(_ account: StoredAccount) {
        guard let client = manager.client(for: account, transport: channels.transport) else { return }
        let folder = manager.dataFolder(for: account.id)
        switch opener {
        case let .atOnce(open):
            finishOpening(account, in: folder, Result { try open(account, client, folder?.database) })
        case let .inBackground(open):
            let attempt = Opening()
            opening = attempt
            setOpeningDatabase(true)
            attempt.task = Task { [weak self] in
                let result: Result<OpenedRepository, any Error>
                do {
                    result = .success(try await open(account, client, folder?.database))
                } catch {
                    result = .failure(error)
                }
                // Closed meanwhile (a sign-out, another account): nothing was started on it,
                // and what was opened beside it (an encrypted session) ends here.
                guard let self, self.opening === attempt else {
                    if case let .success(opened) = result { await opened.close?() }
                    return
                }
                self.opening = nil
                // Before the app hears of the repository: it asks what is still pending.
                self.setOpeningDatabase(false)
                self.finishOpening(account, in: folder, result)
            }
        }
    }

    /// Makes `result` the session's state: the repository with its sync, drafts and data
    /// folder, or why the database cannot be used.
    private func finishOpening(
        _ account: StoredAccount, in folder: AccountDataFolder?, _ result: Result<OpenedRepository, any Error>
    ) {
        let retriesFailed = retriesFailedWhenOpened
        retriesFailedWhenOpened = false
        do {
            let opened = try result.get()
            let session = AccountSyncSession(
                owner: account.id, opened: opened, channels: channels)
            running = session
            #if canImport(CryptoKit) && canImport(CommonCrypto)
            // Before the app hears of the repository and before the launch trigger, so what
            // follows the account sees the status and no status is missed.
            disclosurePrompt = opened.disclosurePrompt
            observeEncryptedSession(opened.encryptedSession, of: session)
            #endif
            setDatabaseUnavailable(nil)
            dataFolder = folder
            // In memory only for a restricted session (issue #81, ``AccountDrafts``).
            let drafts = AccountDrafts.open(in: folder, exposure: contentExposure)
            quickAddDraftStore = drafts.quickAdd
            quickEntryDraftStore = drafts.quickEntry
            taskEditDrafts = drafts.taskEdits
            repository = opened.repository
            onRepositoryChange?(opened.repository)
            guard running === session else { return }
            session.start { [weak self] owner, error in
                guard let self, self.running?.owner == owner else { return }
                self.recordLearnedIdentity()
                self.refreshCredentialsProblem()
                if let error { self.needsSignIn(owner, because: error) }
            }
            refreshCredentialsProblem()
            if retriesFailed { retryFailedChanges() }
        } catch {
            // The database could not be used (issue #28). The account stays signed in and
            // its database stays as it is: the app shows why instead of an empty account,
            // and Retry opens it again. A failure that does not say what it is (the
            // account's folder could not be made, …) is one of opening.
            running = nil
            repository = nil
            setDatabaseUnavailable((error as? DatabaseUnavailable) ?? DatabaseUnavailable(.openFailed))
        }
    }

    private func setDatabaseUnavailable(_ unavailable: DatabaseUnavailable?) {
        if databaseUnavailable != unavailable { databaseUnavailable = unavailable }
        if gate.databaseUnavailable != unavailable { gate.databaseUnavailable = unavailable }
    }

    private func setOpeningDatabase(_ isOpening: Bool) {
        if isOpeningDatabase != isOpening { isOpeningDatabase = isOpening }
        if gate.isOpeningDatabase != isOpening { gate.isOpeningDatabase = isOpening }
    }

    private func close() -> ClosedAccount {
        let closeOpened = running?.opened.close
        let closed = ClosedAccount(sync: running?.stop(), opening: opening?.task, closeOpened: closeOpened)
        #if canImport(CryptoKit) && canImport(CommonCrypto)
        opened?.encryptedSession?.unlocking?.recovery.invalidate()
        blockedEditID = nil
        disclosurePrompt?.close()
        disclosurePrompt = nil
        #endif
        encryptedStatusObservation?.cancel()
        encryptedStatusObservation = nil
        if encryptedSessionStatus != nil { encryptedSessionStatus = nil }
        // An account whose database was still opening counts as open: what follows it
        // outside the windows kept its data and is told now that the account is gone.
        let hadRepository = repository != nil || databaseUnavailable != nil || opening != nil
        running = nil
        opening = nil
        retriesFailedWhenOpened = false
        setOpeningDatabase(false)
        repository = nil
        // The notice belongs to the account that was open: none after a sign-out, and
        // another account's database is opened and judged on its own.
        setDatabaseUnavailable(nil)
        dataFolder = nil
        // A window still open on this account must not write its draft back (sign-out
        // deletes the folder; another account has its own draft).
        quickAddDraftStore?.close()
        quickAddDraftStore = nil
        quickEntryDraftStore?.close()
        quickEntryDraftStore = nil
        taskEditDrafts?.close()
        taskEditDrafts = nil
        if hadRepository { onRepositoryChange?(nil) }
        return closed
    }

    private func needsSignIn(_ id: AccountID, because error: AppError) {
        guard id == account?.id, channels.transport.pauseReason == nil, let status = AccountStatus(signInError: error)
        else { return }
        manager.markNeedsSignIn(id, because: error)
        account?.status = status
        channels.pause(because: status.error ?? error)
        gate.markNeedsSignIn(status)
    }
}

#if canImport(CryptoKit) && canImport(CommonCrypto)
// The open account’s encrypted session (issue #81).
extension AccountSession {
    /// Look up the task only once the user asks to review this particular edit.
    public func reviewBlockedEdit(_ id: UUID) async -> BlockedEditReview? {
        guard let gate = opened?.encryptedSession, let offer = gate.reviewableEdit, offer.id == id,
            let repository, gate.owner == account?.id
        else { return nil }
        var tasks = repository.task(offer.proposal.taskID).makeAsyncIterator()
        guard let row = await tasks.next(), let task = row, !Task.isCancelled,
            task.id == offer.proposal.taskID, opened?.encryptedSession === gate, gate.reviewableEdit?.id == id
        else { return nil }
        let text = offer.proposal.isTitle ? task.title : (task.notes ?? "")
        // Bound the text laid out by SwiftUI even when encryption rejected a very large field.
        let excerpt = text.prefix(512)
        let preview = String(excerpt) + (excerpt.endIndex == text.endIndex ? "" : "…")
        return BlockedEditReview(
            id: id, title: String(task.title.prefix(160)), isTitle: offer.proposal.isTitle,
            isRevokedShared: offer.proposal.isRevokedShared, preview: preview)
    }

    /// The button confirms a specific, previously reviewed edit, never the latest one.
    public func discardBlockedEdit(_ review: BlockedEditReview) async -> Bool {
        guard let gate = opened?.encryptedSession, gate.owner == account?.id, gate.reviewableEdit?.id == review.id,
            let transport = gate.unlocking
        else { return false }
        let discarded = (try? await transport.discardBlockedEdit(review.id)) == true
        guard opened?.encryptedSession === gate else { return false }
        blockedEditID = gate.reviewableEdit?.id
        if discarded { await sync.refresh() }
        return discarded
    }

    /// A model that unlocks the open account through its own encrypted session, the same
    /// transport its sync uses; `nil` when no encrypted session that can unlock is open (an
    /// ordinary session, or an account stored without its server user ID). The model stops
    /// working when the account closes: it then reports the account as unavailable. After
    /// an unlock, sync runs as the user's own request.
    public func makeEncryptedUnlock() -> AccountUnlockModel? {
        guard let account, encryptedTransport(for: account.id) != nil else { return nil }
        let model = AccountUnlockModel(
            account: account.id,
            connection: EncryptedAccountUnlock(transport: { [weak self] id in await self?.encryptedTransport(for: id) })
        )
        model.onUnlock = { [weak self] id in self?.encryptedUnlockSaved(id) }
        return model
    }

    /// The open session's transport, only for the account it belongs to.
    func encryptedTransport(for id: AccountID) -> EncryptedAccountTransport? {
        guard account?.id == id, let gate = opened?.encryptedSession, gate.owner == id else { return nil }
        return gate.unlocking
    }

    private func encryptedUnlockSaved(_ id: AccountID) {
        guard account?.id == id, let gate = opened?.encryptedSession, gate.owner == id else { return }
        let sync = sync
        Task {
            await gate.unlockSaved()
            await sync.refresh(manual: true)
        }
    }

    /// Follows the status of `gate` while `session` is the running one.
    private func observeEncryptedSession(_ gate: EncryptedSessionTransport?, of session: AccountSyncSession) {
        encryptedStatusObservation?.cancel()
        encryptedStatusObservation = nil
        guard let gate else {
            if encryptedSessionStatus != nil { encryptedSessionStatus = nil }
            return
        }
        encryptedSessionStatus = gate.currentStatus
        blockedEditID = gate.reviewableEdit?.id
        let statuses = gate.statuses()
        encryptedStatusObservation = Task { [weak self] in
            for await status in statuses {
                guard !Task.isCancelled, let self, self.running === session else { return }
                if !self.contentExposure.showsAccountContent(at: status) { self.disclosurePrompt?.cancel() }
                self.blockedEditID = gate.reviewableEdit?.id
                if self.encryptedSessionStatus != status { self.encryptedSessionStatus = status }
            }
        }
    }
}
#endif
