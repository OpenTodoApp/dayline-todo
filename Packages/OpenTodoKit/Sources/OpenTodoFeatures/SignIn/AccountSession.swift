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
    /// What the ordinary client's own profile checks found, for an account stored before its
    /// encryption setting was (``AccountManager/confirmUnencrypted(_:of:)``). `nil` for
    /// encrypted sessions, and when there is no client (tests).
    package var ordinaryCheck: OrdinaryAccountCheck?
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
        let check = OrdinaryAccountCheck()
        let repository = try LiveRepository.open(
            databaseAt: url, client: client.requiringOrdinaryAccount(userID: userID, reportingTo: check),
            userID: userID.flatMap { $0.isEmpty ? nil : UserID($0) })
        var opened = OpenedRepository(
            repository: repository, sync: .live(repository),
            live: .live(client: client, engine: repository.syncEngine),
            userID: { repository.userID?.rawValue })
        opened.ordinaryCheck = check
        return opened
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
///   are sent again. A rejection that sync still reports about the credential from before
///   counts for nothing (``AccountSyncSession/retryAfterSignIn()``).
/// - **Replacing an account** (issue #154): an already enrolled server must be selected through
///   the picker. For other servers or a different user on this server, when the token flow of
///   "Sign in again" returns another OpenTodo user, or one that nothing confirms to be the
///   same (``SignInGateModel/AccountSwitchRequest/identityIsUnconfirmed``), the gate asks first, with the old
///   account's unsent changes (``UnsentChanges``). After the user confirms, the old account
///   is signed out as below (its credentials, Access web data and data folder deleted, its
///   notifications and Watch link following ``onRepositoryChange``), then the new one is
///   stored and opened. Cancelling changes nothing.
/// - **Several servers** (issue #54, when the manager allows them): ``addServer(_:)`` and
///   ``switchServer(to:)`` open another account without signing this one out. One account is
///   open in the windows at a time. With timed reminders on, other eligible accounts
///   also sync through their own clients. Sign-out removes only the open account.
/// - **Sign-out** (after the gate's warning about unsent changes): the sign-out is put on
///   record first (``AccountManager/beginSignOut(_:)``, written before the gate's
///   confirmation returns), sync stops (no more triggers, the engine's scheduled runs
///   cancelled), the repository is closed, and the account's credentials, Access web data
///   and local data are deleted. The local data is the account's ``AccountDataFolder``: the
///   database, the Quick Add draft, the Mac's Quick Entry draft, unsaved task edits and the
///   iPhone's ledger of Watch commands. What could not be deleted is tried again at the next launch and before
///   the next account is stored (security review S02).
/// - **Interrupted sign-out** (issue #81): confirming retires the account for the extensions
///   for good, just before the sign-out is on record. The confirmation is written before that
///   (``extensionSaves``), so a launch that finds both finishes the sign-out and never opens
///   the account. An account of which only one is known stays as it is, with
///   ``StorageNotice/signOutInterrupted``; the notice's Retry asks the sign-out question again.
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
        /// The other accounts' stores, each one's end (``AccountSession/retire(_:)``).
        var reminders: [Task<Void, Never>]
        var sync: SyncTarget?
        var opening: Task<Void, Never>?
        /// ``OpenedRepository/close``: first, so no exchange of the closed session goes on.
        var closeOpened: (@Sendable () async -> Void)?

        func finish() async {
            for closing in reminders { await closing.value }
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
    /// Every account stored on this device, the open one included, in the order they were
    /// added (issue #54). After a sign-out the others are still here, and none is open until
    /// ``switchServer(to:)``.
    public private(set) var enrolledAccounts: [StoredAccount] = []
    /// `true` while ``switchServer(to:)`` or ``addServer(_:)`` runs.
    public private(set) var isChangingServer = false
    /// Why the last sign-in from ``makeServerSignInModel(onCompletion:)``, or one that
    /// finished in the sign-in flow while signed out, was not stored; `nil` once one was, or
    /// after ``dismissServerChangeFailure()``.
    public private(set) var serverChangeFailure: ServerChangeError?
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
    /// Whether the open encrypted session has been unlocked since it opened. Until then
    /// ``EncryptedSessionStatus/locked`` only means that the app has just started.
    @ObservationIgnored private(set) var encryptedSessionWasUnlocked = false
    #if canImport(CryptoKit) && canImport(CommonCrypto)
    public private(set) var disclosurePrompt: SharedDisclosurePrompt?
    /// Presentation identity only. No account data is displayed in the paused banner.
    public private(set) var blockedEditID: UUID?
    /// The same for changes that can only be reviewed and discarded together.
    public private(set) var blockedGroupID: UUID?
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
    /// Called when ``encryptedSessionStatus`` changes while the account stays open (unlocked,
    /// locked, blocked), so the notifications follow at once (``notificationPrivacy``). Opening
    /// and closing an account call ``onRepositoryChange`` instead.
    @ObservationIgnored public var onEncryptedSessionStatusChange: (@MainActor () -> Void)?
    /// Called when the open account turned out not to be encrypted while its repository
    /// stays open (an account stored by 1.0, issue #54). ``account`` and ``enrolledAccounts``
    /// are already set. What keeps its own copy of the accounts (favorites, saved lists)
    /// reads them again; nothing else has to follow, and undo and drafts stay.
    @ObservationIgnored public var onAccountConfirmedUnencrypted: (@MainActor () -> Void)?
    /// The App Group folder the live app shares with its extensions
    /// (``AppLaunchMode/sharesDataWithExtensions``), set once at launch: the sign-out and
    /// account-switch questions count what the Share extension and the widgets saved there
    /// for the signed-in account and the app has not taken in, also while its database is not
    /// open, and confirming retires the account there (``ExtensionSaves``, audit 1). `nil` in
    /// tests and on fixture data.
    @ObservationIgnored public var extensionContainer: SharedContainer?

    /// Asked before another account opens, while this one still is: the app writes what only
    /// it holds (Quick Add's text that waits for its next write) and takes in what the
    /// extensions queued. `false` keeps this account open
    /// (``ServerChangeError/unsavedEdits``).
    @ObservationIgnored public var prepareForServerChange: (@MainActor () async -> Bool)?

    #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
    @ObservationIgnored var combinedFixtures: [AccountID: FixtureRepository] = [:]
    #endif

    /// How long a new task waits for its server to confirm the workspace
    /// (``hasCurrentWorkspaces(_:)``).
    @ObservationIgnored var workspaceCheckLimit = Duration.seconds(5)

    private let manager: AccountManager
    private let signInService: any SignInService
    /// The network of what is open now. Paused for good when it closes, so a window or a
    /// sync run that still holds the closed account's repository sends nothing any more.
    @ObservationIgnored private var connection: PausableTransport?
    private struct WeakRepository {
        weak var repository: LiveRepository?
    }
    /// Closed ordinary repositories that something may still hold. Their databases close
    /// before the same account opens encrypted (``LiveRepository/closeForUpgrade()``).
    @ObservationIgnored private var lingering: [AccountID: [WeakRepository]] = [:]
    private let channels: AccountSyncChannels
    /// The set of other eligible sources changed without a repository handoff.
    @ObservationIgnored public var onConnectedAccountsChange: (@MainActor () -> Void)?
    @ObservationIgnored private var reminderStores: [AccountID: ConnectedReminderStore] = [:]
    /// The stores that are out of use but may still have their database open. Nobody opens an
    /// account's database again before its last one is done.
    @ObservationIgnored private var closingReminderStores: [AccountID: (id: UUID, task: Task<Void, Never>)] = [:]
    private let opener: Opener
    @ObservationIgnored private var opening: Opening?
    /// Failed changes are to be sent again, asked for while the database was opening.
    @ObservationIgnored private var retriesFailedWhenOpened = false
    private var running: AccountSyncSession?
    private var opened: OpenedRepository? { running?.opened }
    /// The sign-out or account switch whose background part still runs; the next
    /// transition waits for it.
    private var transition: Task<Void, Never>?
    @ObservationIgnored private var pendingTransitions = 0
    /// Counts the gate's sign-outs, so a sign-in that waited for a transition knows whether
    /// it is still wanted.
    @ObservationIgnored private var signOutCount = 0
    /// Why the open account's credentials cannot be read from the Keychain, while they
    /// cannot (issue #387).
    private var credentialsProblem: CredentialStoreError?
    /// Whether this launch still has to ask the server about a stored "token rejected".
    @ObservationIgnored private var recheckIsDue = false
    /// The accounts whose server explicitly said in this launch that they are not encrypted, to a
    /// sign-in or to their own client. The stored list alone does not let an account's names back into
    /// the shared folder: it can be older than what the folder has on record
    /// (``SharedContainer/isWithheldUntilSignIn(_:)``).
    @ObservationIgnored private(set) var confirmedUnencrypted: Set<AccountID> = []
    /// A list left the shared folder and the widgets were not asked to read it again yet
    /// (``takeWidgetReload()``).
    @ObservationIgnored var needsWidgetReload = false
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
        self.signInService = signInService
        self.opener = opener
        self.launchExposure = contentExposure
        let current = manager.currentAccount
        account = current
        enrolledAccounts = manager.accounts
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
        gate.canReplaceAccount = { [weak self] result in
            guard let self, let current = self.account else { return false }
            guard manager.allowsMultipleAccounts,
                let enrolled = manager.accounts.first(where: {
                    $0.id != current.id && $0.account.server == result.account.server
                })
            else { return true }
            // Even a matching login should renew that account through the picker.
            // Replacing this one would delete its offline work unnecessarily.
            self.serverChangeFailure = manager.enrolment(of: result) == .unconfirmed
                ? .unconfirmedIdentity : .serverInUse(enrolled.id)
            return false
        }
        gate.hasUnconfirmedIdentity = { result in manager.hasUnconfirmedIdentity(result) }
        gate.onEncryptionReport = { [weak self] result in self?.encryptionReported(to: result) }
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
        if manager.allowsMultipleAccounts {
            gate.signOutOwner = { [weak self] in self?.account?.id.rawValue }
        }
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
    /// - a signed-out account whose data could not be deleted yet (S02), or the open account
    ///   when its sign-out was interrupted (issue #81);
    /// - an account whose credentials the Keychain cannot hand out right now (issue
    ///   #387), below a sign-in that is not saved: that one lives in memory and needs none.
    public nonisolated static func storageNotice(
        problem: AccountStorageError?, isStoreAvailable: Bool, hasAccount: Bool, hasUnfinishedSignOut: Bool,
        unreadableCredentials: CredentialStoreError? = nil, interruptedSignOut: Bool = false
    ) -> StorageNotice? {
        if problem?.isSigningProblem == true || unreadableCredentials?.isMissingEntitlement == true {
            return .signingProblem
        }
        if !isStoreAvailable { return hasAccount ? .signInNotSaved : .storeUnavailable }
        if problem != nil { return .signInNotSaved }
        if hasAccount, unreadableCredentials != nil { return .credentialsUnavailable }
        if hasAccount, interruptedSignOut { return .signOutInterrupted }
        return hasUnfinishedSignOut ? .signOutUnfinished : nil
    }

    /// During a handoff the registry selects the next account before the previous
    /// repository closes. The Watch must stop serving the old account at that point.
    /// An unreadable registry gives no information about removals.
    public var integrationAccounts: (enrolled: [String], selected: String?)? {
        guard manager.isStoreAvailable else { return nil }
        return (manager.accounts.map { $0.id.rawValue }, manager.currentAccount?.id.rawValue)
    }

    private func refreshEnrolledAccounts() {
        let accounts = manager.accounts
        if enrolledAccounts != accounts {
            // A sign-out takes the open account off the list before its repository closes. Until that
            // is done nothing may show its titles again, and only the list has the report.
            if isReportedEncrypted, let open = account?.id, !accounts.contains(where: { $0.id == open }) {
                account?.encryptionReported = true
            }
            enrolledAccounts = accounts
            // In the same step: nothing that closes or opens for the change may hold this up. A
            // write that fails is tried again by ``ShareCapture/refresh()``.
            if let extensionContainer { withholdEncryptedAccounts(in: extensionContainer) }
            onConnectedAccountsChange?()
        }
    }

    private func refreshStorageNotice() {
        refreshEnrolledAccounts()
        let notice = Self.storageNotice(
            problem: storageProblem, isStoreAvailable: manager.isStoreAvailable, hasAccount: account != nil,
            hasUnfinishedSignOut: manager.hasUnfinishedSignOut, unreadableCredentials: credentialsProblem,
            interruptedSignOut: hasInterruptedSignOut)
        if notice != storageNotice { storageNotice = notice }
        if gate.storageNotice != notice { gate.storageNotice = notice }
    }

    /// "Retry" on the storage notice.
    /// - An account list that could not be read is read again
    ///   (``AccountManager/reloadStore()``); the stored account, if there is one, then opens
    ///   as at launch.
    /// - A sign-out that is not finished is tried again
    ///   (``AccountManager/finishPendingSignOuts()``), after whatever transition still runs.
    ///   When it is the open account's and was interrupted, the sign-out question shows again,
    ///   with what would be lost now: nothing is deleted without its answer.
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
            if manager.hasUnfinishedSignOut {
                let manager = manager
                enqueue { await manager.finishPendingSignOuts() }
                await transition?.value
                refreshStorageNotice()
            }
        case .signOutInterrupted:
            guard hasInterruptedSignOut else { return }
            let gate = gate
            await gate.requestSignOut(counting: { await gate.unsentChangeCount?() })
        case .signingProblem, .signInNotSaved, nil:
            break
        }
    }

    /// Whether the open account's sign-out was interrupted and has to be asked about again
    /// (``AccountManager/hasInterruptedSignOut(of:)``).
    private var hasInterruptedSignOut: Bool {
        account.map { manager.hasInterruptedSignOut(of: $0.id) } ?? false
    }

    #if canImport(CryptoKit)
    /// Where the signed-in account keeps its key for sealed shares (``settleShareInbox()``).
    var shareInboxKeys: ShareInboxKeyStore? { account.flatMap { manager.shareInboxKeys(for: $0.id) } }
    #endif

    /// The signed-in account's saves in ``extensionContainer``, whether or not its database
    /// is open; `nil` without a container or an account. An encrypted account's too: its sealed
    /// shares (issue #81) are counted without being opened, and go when it signs out. Confirming
    /// puts the sign-out on the account list before the account is retired
    /// (``AccountManager/confirmSignOut(_:)``).
    var extensionSaves: ExtensionSaves? {
        guard let extensionContainer, let account else { return nil }
        var saves = ExtensionSaves(
            container: extensionContainer, accountID: account.id.rawValue,
            ledgerFile: manager.dataFolder(for: account.id)?.extensionCommandLedger)
        let manager = manager
        let id = account.id
        saves.confirmationRecord = ExtensionSaves.ConfirmationRecord(
            write: { manager.confirmSignOut(id) }, withdraw: { manager.withdrawSignOutConfirmation(of: id) })
        return saves
    }

    /// `true` while no account shows only because the account list could not be read
    /// (issue #387), or because it can't be told yet whether a confirmed sign-out went on
    /// (issue #81): nobody is known to be signed out. The app then takes nothing of the stored account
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
    /// available (the first unlock after a restart); it costs next to nothing when nothing is
    /// wrong.
    /// - An account list that could not be read is read again; the stored account opens.
    /// - A database that could not be used is opened again (issue #28).
    /// - Credentials the Keychain could not hand out are read again; sync runs as a run the
    ///   app starts itself (`manual: false`), which sends nothing while the server's
    ///   `Retry-After` lasts (owner decision of 2026-12-17).
    /// - A stored "token rejected" is checked with the server, until one check in this
    ///   launch got an answer about the token.
    /// - The open account is looked up again among the retired ones, which the launch may not
    ///   have been able to read (``AccountManager/hasInterruptedSignOut(of:)``).
    public func recoverSignIn() async {
        // An account that this call opened has just tried its database.
        if !reloadStore() { retryDatabase() }
        refreshStorageNotice()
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
        guard let current = manager.currentAccount else {
            // Nobody is signed in after all: an address for sealed shares that was kept goes.
            settleShareInbox()
            return false
        }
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
        // Another account opened meanwhile, whose own check waited for this one.
        if account?.id != id { await recheckRejectedToken() }
    }

    private func finishRecheck(of id: AccountID) async {
        let result = await manager.recheckRejectedToken(id)
        // The server may have said that the account is encrypted now, whichever is open meanwhile, also
        // when the Keychain can't say yet what that means for the entry.
        if result == .rejected || result == .undecided { refreshEnrolledAccounts() }
        // Another account is open: what is due now is its own check.
        guard account?.id == id else { return }
        // Signed in again while the check ran.
        guard account?.status == .tokenRejected else {
            recheckIsDue = false
            return
        }
        switch result {
        case .undecided:
            refreshCredentialsProblem()
        case .rejected:
            recheckIsDue = false
        case .encryptionUnconfirmed:
            // The token works, so the app stops saying that it doesn't. Everything else stays
            // as it is until the new sign-in: the stored status, and that nothing is sent.
            recheckIsDue = false
            gate.markEncryptionUnconfirmed(tokenWorks: true)
        case .accepted:
            recheckIsDue = false
            account?.status = .active
            refreshEnrolledAccounts()
            channels.resume()
            gate.signedInAgain()
            retryFailedChanges()
        }
    }

    /// The server menu can appear during sign-out. Observe the queue draining so the
    /// remaining accounts become selectable when the last deletion finishes.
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
        refreshEnrolledAccounts()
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
        if pendingTransitions == 0 { onConnectedAccountsChange?() }
    }

    private func store(_ result: SignInResult) {
        // Next to other servers' accounts, a sign-in must not enrol one of them twice or put
        // a second user on a server. Nobody is signed in here (a stored account's own
        // sign-in never conflicts), so the sign-in flow starts again.
        if manager.allowsMultipleAccounts, let conflict = manager.conflict(of: result) {
            serverChangeFailure = ServerChangeError(conflict)
            gate.signOut(confirming: SignInGateModel.SignOutRequest(unsentChangeCount: 0))
            return
        }
        serverChangeFailure = nil
        takeWaitingReport()
        // When the Keychain refuses, the account still works for this launch; the next
        // launch asks again.
        let (stored, problem) = manager.store(result)
        noteAnswer(of: result, for: stored)
        adopt(stored, problem: problem)
    }

    /// Goes on with an account whose new sign-in was just stored.
    private func adopt(_ stored: StoredAccount, problem: AccountStorageError?) {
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
            // Closing publishes the account list to favorites and saved views. Retire
            // the old plaintext metadata now, even if the sealed store never opens.
            refreshEnrolledAccounts()
            let stopping = close()
            // Closing the ordinary store is part of opening the sealed one. Keep the
            // window gate up and let waitUntilOpened follow both stages.
            let attempt = Opening()
            opening = attempt
            setOpeningDatabase(true)
            enqueue { [weak self] in
                await stopping.finish()
                let ready: Bool
                do {
                    try await ordinary?.closeForUpgrade()
                    // And what a window kept from before the account was closed for another.
                    ready = await self?.closeLingeringRepositories(of: stored) ?? false
                } catch {
                    ready = false
                }
                guard let self, self.opening === attempt else { return }
                self.opening = nil
                self.setOpeningDatabase(false)
                guard ready else {
                    self.setDatabaseUnavailable(DatabaseUnavailable(.openFailed))
                    return
                }
                self.open(stored)
            }
            attempt.task = transition
            return
        }
        if stored.id == account?.id, opened != nil || opening != nil {
            // The client asks for the credentials with every request, so a database that is
            // still being opened for this account goes on with the new ones too.
            account = stored
            // Whatever this sign-in did not say, a check from before it must not answer.
            opened?.ordinaryCheck?.reset()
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
        account = stored
        if lingering[stored.id] != nil || !closed.reminders.isEmpty {
            reopen(stored, after: closed)
            return
        }
        Task { await closed.finish() }
        open(stored)
    }

    private func reauthenticateAccess(freshSession: Bool) async throws(AppError) -> Bool {
        guard let account else { return false }
        let signedIn: Bool
        do {
            signedIn = try await manager.reauthenticateAccess(account.id, freshSession: freshSession)
        } catch {
            refreshEnrolledAccounts()
            // Another account is open by now: this failure is not about it.
            guard self.account?.id == account.id else { return false }
            if let status = manager.accounts.first(where: { $0.id == account.id })?.status {
                self.account?.status = status
            }
            throw error
        }
        refreshEnrolledAccounts()
        guard signedIn, self.account?.id == account.id else { return false }
        self.account?.status = .active
        // The rejected Access login suspended the profile guard too. The next sync
        // must check the profile again with the replacement login.
        opened?.ordinaryCheck?.reset()
        refreshCredentialsProblem()
        channels.resume()
        retryFailedChanges()
        return true
    }

    /// Sends the account's failed changes again: now, or as soon as its database is open.
    private func retryFailedChanges() {
        if let running {
            running.retryAfterSignIn()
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
        // deletion and never opens the account again. When it can't be written, the deletion
        // goes on, the storage notice offers Retry, and the confirmation that was written before
        // the account was retired lets the next launch finish.
        manager.beginSignOut(account.id)
        // The close callback must distinguish removal from a temporary handoff.
        refreshEnrolledAccounts()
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
        refreshEnrolledAccounts()
    }

    /// Records once that the open account is not encrypted, when it was stored without
    /// saying (1.0), or its new sign-in left a report open (``StoredAccount/encryptionReported``),
    /// and the server has just said so to its own client. The repository, sync and drafts go on
    /// as they are.
    private func recordUnencryptedAccount() {
        guard let account, running?.owner == account.id, let profile = opened?.ordinaryCheck?.confirmed else { return }
        guard account.account.encryptionEnabled == nil || account.encryptionReported == true else {
            // Once per launch: the folder may still withhold an account that is on the list as it was
            // before a report, because the app ended while the list could not be written.
            if account.account.encryptionEnabled == false, account.account.userID == profile.userID,
                confirmedUnencrypted.insert(account.id).inserted, let extensionContainer
            {
                withholdEncryptedAccounts(in: extensionContainer)
            }
            return
        }
        guard let stored = manager.confirmUnencrypted(profile, of: account.id) else { return }
        confirmedUnencrypted.insert(account.id)
        self.account = stored
        refreshEnrolledAccounts()
        onAccountConfirmedUnencrypted?()
    }

    /// Keeps that the server said that the account is not encrypted, when it told `result` so.
    private func noteAnswer(of result: SignInResult, for stored: StoredAccount) {
        if result.account.encryptionEnabled == false, !stored.isWithheldFromExtensions {
            confirmedUnencrypted.insert(stored.id)
        }
    }

    /// Hears from the own client of `id`, open or not, when its server says that the account is
    /// encrypted now, whichever request asked.
    private func followEncryptionReports(of id: AccountID, by check: OrdinaryAccountCheck?) {
        check?.onEncryptionReport { [weak self] check in
            Task { @MainActor [weak self] in
                // Nothing to take once a new sign-in, or the sync's own error, was quicker.
                if check.takeReportedEncryption() { self?.encryptionReported(of: id) }
            }
        }
    }

    /// Before a sign-in is stored: a report that the open account's client has just heard still waits
    /// for its turn on the main actor (``followEncryptionReports(of:by:)``), and the sign-in would drop
    /// it. It is newer than the answer that the sign-in was told.
    private func takeWaitingReport() {
        guard let account, opened?.ordinaryCheck?.takeReportedEncryption() == true else { return }
        manager.recordReportedEncryption(of: account.id)
        refreshEnrolledAccounts()
    }

    /// The encryption of `id` was turned on elsewhere (issue #128). Its lists and names leave the
    /// shared folder in this step, and it needs a new sign-in. That one opens it sealed, or is told
    /// that it is not encrypted any more. Until then its repository, drafts, outbox and queued
    /// saves stay, and nothing is sent.
    private func encryptionReported(of id: AccountID) {
        guard manager.recordReportedEncryption(of: id) else { return }
        if id == account?.id {
            needsSignIn(id, because: .expired)
            // Also when an ended Access session has paused it already: that login is not enough now.
            account?.status = .tokenRejected
            gate.markNeedsSignIn(.tokenRejected)
        } else if let store = reminderStores[id] {
            retire(store)
        }
        refreshEnrolledAccounts()
    }

    /// The same, told to a sign-in that is not finished and may never be. It counts for the stored
    /// account it renews, and for no other user of that server. An entry that lost its encryption
    /// has words of its own for that sign-in (``AccountManager/hasLostEncryption(_:)``). While the
    /// Keychain can't say whether it did, only the account's lists go.
    private func encryptionReported(to result: SignInResult) {
        guard case let .renewal(id) = manager.enrolment(of: result),
            let stored = manager.accounts.first(where: { $0.id == id })
        else { return }
        switch manager.hasLostEncryption(stored) {
        case true?: break
        case false?: encryptionReported(of: id)
        case nil:
            guard manager.recordReportedEncryption(of: id, keepingStatus: true) else { return }
            // Still signed in, so a "not encrypted" that its own client heard before must not settle it.
            if id == account?.id, account?.status == .active { opened?.ordinaryCheck?.reset() }
            refreshEnrolledAccounts()
        }
    }

    // MARK: - Several servers

    /// Whether the app can offer another server next to the open one: ``addServer(_:)``
    /// would not refuse because of what this device can store. `false` while nothing is
    /// stored (the sign-in flow signs in to the first server).
    public var canAddServer: Bool {
        !enrolledAccounts.isEmpty && !isChangingServer && canChangeServer
    }

    /// A sign-in that is only in memory would not survive another account opening.
    private var canChangeServer: Bool {
        storageProblem == nil && manager.allowsMultipleAccounts && manager.isStoreAvailable
    }

    /// Closes the open account and opens the stored account `id` in its place; also after a
    /// sign-out or a launch that left none open. Does nothing when `id` is open already.
    ///
    /// Nobody is signed out: the account that closes keeps its credentials, drafts and unsent
    /// changes on this device, and goes on with them when it opens again. An encrypted one
    /// has to be unlocked again.
    ///
    /// Returns once `id` is the current account, which can be before its database is open
    /// (``isOpeningDatabase``, ``waitUntilOpened()``). A database that does not open is
    /// ``databaseUnavailable``, and a credential that stopped working "Sign in again", as
    /// after a launch; neither is thrown.
    /// - Throws: why nothing changed.
    public func switchServer(to id: AccountID) async throws(ServerChangeError) {
        guard id != account?.id else { return }
        try beginServerChange()
        defer {
            isChangingServer = false
            if !isOpeningDatabase { onConnectedAccountsChange?() }
        }
        guard manager.accounts.contains(where: { $0.id == id }) else { throw .unknownServer }
        try await prepareToClose()
        let stored: StoredAccount
        do {
            stored = try manager.switchCurrent(to: id)
        } catch {
            throw ServerChangeError(error)
        }
        show(stored)
    }

    /// Stores a finished sign-in to a further server and opens it, as ``switchServer(to:)``
    /// opens a stored one. The sign-in of an account that is stored already renews that
    /// account, with its data and unsent changes, and opens it: that is how a server whose
    /// token stopped working is connected again.
    /// - Throws: why nothing changed: the open account stays open, and neither the sign-in's
    ///   account nor its credentials are kept.
    public func addServer(_ result: SignInResult) async throws(ServerChangeError) {
        try beginServerChange()
        defer {
            isChangingServer = false
            if !isOpeningDatabase { onConnectedAccountsChange?() }
        }
        recordLearnedIdentity()
        if let account, manager.enrolment(of: result) == .renewal(account.id) {
            // Nothing closes for the open account's own new token.
            await waitForTransition()
            guard self.account?.id == account.id else { throw .busy }
            takeWaitingReport()
        } else {
            // Before anything of the open account is touched.
            if let conflict = manager.conflict(of: result) { throw ServerChangeError(conflict) }
            try await prepareToClose()
        }
        let stored: StoredAccount
        let isNew: Bool
        do {
            (stored, isNew) = try manager.enrol(result)
        } catch {
            throw ServerChangeError(error)
        }
        serverChangeFailure = nil
        noteAnswer(of: result, for: stored)
        if stored.id == account?.id {
            gate.show(stored.account)
            adopt(stored, problem: nil)
        } else {
            show(stored)
            // What failed while its credential did not work.
            retriesFailedWhenOpened = !isNew
        }
    }

    /// The sign-in flow for a further server, with an empty address. When the user finishes
    /// it, its account is stored and opened by ``addServer(_:)``: the app presents the model
    /// and does not call that itself.
    ///
    /// A model finishes once. After a failure (also in ``serverChangeFailure``) the app drops
    /// it and makes a new one to try again. Keep `onCompletion` from retaining the model.
    /// - Parameter onCompletion: called once with how ``addServer(_:)`` ended.
    public func makeServerSignInModel(
        onCompletion: (@MainActor (Result<Void, ServerChangeError>) -> Void)? = nil
    ) -> SignInModel {
        serverChangeFailure = nil
        let model = SignInModel(service: signInService)
        model.onEncryptionReport = { [weak self] in self?.encryptionReported(to: $0) }
        let source = account?.id
        let generation = signOutCount
        model.onFinish = { [weak self] result in
            Task {
                guard let self else { return }
                guard self.account?.id == source, self.signOutCount == generation else {
                    onCompletion?(.failure(.busy))
                    return
                }
                do throws(ServerChangeError) {
                    try await self.addServer(result)
                    onCompletion?(.success(()))
                } catch {
                    self.serverChangeFailure = error
                    onCompletion?(.failure(error))
                }
            }
        }
        return model
    }

    public func dismissServerChangeFailure() { serverChangeFailure = nil }

    private func beginServerChange() throws(ServerChangeError) {
        guard canChangeServer else { throw .unavailable }
        // An Access login for the open account may still be on screen.
        guard !isChangingServer, !gate.isSigningInAgain else { throw .busy }
        isChangingServer = true
    }

    private func waitForTransition() async {
        while let transition { await transition.value }
    }

    /// Makes sure that nothing of the open account is lost when it closes, and that it is
    /// still the open one afterwards. No suspension between the last check and the caller.
    private func prepareToClose() async throws(ServerChangeError) {
        await waitForTransition()
        let (id, generation) = (account?.id, signOutCount)
        // Saves what may be saved without asking; the rest goes to the account's file.
        let edits = taskEditDrafts
        if let edits, await !edits.saveAll(addsSubtasks: false) { throw .unsavedEdits }
        if let prepareForServerChange, await !prepareForServerChange() { throw .unsavedEdits }
        guard account?.id == id, signOutCount == generation, transition == nil, canChangeServer,
            !gate.isSigningInAgain
        else { throw .busy }
        // Typed meanwhile.
        if let taskEditDrafts, !taskEditDrafts.recordAll() { throw .unsavedEdits }
        for store in [quickAddDraftStore, quickEntryDraftStore] {
            store?.flush()
            // A restricted account's draft is in memory only and would end with it.
            if store?.problem == .notStored || store?.problem == .sessionOnly { throw .unsavedEdits }
        }
        if hasWaitingExtensionSaves { throw .extensionSavesWaiting }
    }

    /// Whether the extensions saved something for the open account that has to be in its database
    /// before another one opens.
    ///
    /// Nothing does for an account that is known to be encrypted (issue #81). The app never takes
    /// its plain queue in by itself, so waiting for that would never end. What was saved there
    /// before the encryption names this account, as its sealed shares do: no other account takes it
    /// in or removes it, and it waits for this one's return, where the user decides about it
    /// (``ExtensionCommandIntake/earlierSaves``). Sign-out still counts it.
    private var hasWaitingExtensionSaves: Bool {
        guard let extensionContainer, let account, account.account.encryptionEnabled != true else { return false }
        let saves = ExtensionSaves(
            container: extensionContainer, accountID: account.id.rawValue,
            ledgerFile: manager.dataFolder(for: account.id)?.extensionCommandLedger)
        return saves.mayHaveUnsealed
    }

    /// Closes the open account and opens `stored`, which the manager made current.
    private func show(_ stored: StoredAccount) {
        // The question was about the account that closes.
        gate.cancelSignOut()
        // Reports `nil` while the session and the gate still name that account, so what
        // follows it outside the windows is hidden and not signed out.
        let closed = close()
        account = stored
        credentialsProblem = nil
        recheckIsDue = stored.status == .tokenRejected
        // The closed account's requests stop with its own connection.
        if let error = stored.status.error { channels.pause(because: error) } else { channels.resume() }
        gate.show(stored.account, signInAgainReason: stored.status)
        refreshCredentialsProblem()
        refreshStorageNotice()
        reopen(stored, after: closed)
        if recheckIsDue { Task { [weak self] in await self?.recheckRejectedToken() } }
    }

    /// Opens `stored` once what `closed` left has ended, so an account that is opened again
    /// at once never has two databases being opened, and an encrypted session's key is gone
    /// before another account opens. Counts as opening from the start.
    private func reopen(_ stored: StoredAccount, after closed: ClosedAccount) {
        let attempt = Opening()
        opening = attempt
        setOpeningDatabase(true)
        attempt.task = Task { [weak self] in
            await closed.finish()
            let isFree = await self?.closeLingeringRepositories(of: stored) ?? false
            guard let self, self.opening === attempt else { return }
            self.opening = nil
            self.setOpeningDatabase(false)
            guard isFree else {
                self.setDatabaseUnavailable(DatabaseUnavailable(.openFailed))
                return
            }
            // With what a sign-in or the server changed meanwhile.
            self.open(self.account ?? stored)
        }
    }

    /// Ends the ordinary connections to a database that opens encrypted now.
    /// - Returns: `false` when one could not be closed; the database is then left alone.
    private func closeLingeringRepositories(of stored: StoredAccount) async -> Bool {
        guard stored.account.encryptionEnabled == true, let held = lingering[stored.id] else { return true }
        do {
            for entry in held { try await entry.repository?.closeForUpgrade() }
        } catch {
            return false
        }
        lingering[stored.id] = nil
        return true
    }

    // MARK: - Repository

    private func open(_ account: StoredAccount) {
        connection?.pause(because: .offline)
        let transport = PausableTransport(channels.transport)
        connection = transport
        guard let client = manager.client(for: account, transport: transport) else { return }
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
            followEncryptionReports(of: account.id, by: opened.ordinaryCheck)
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
                self.recordUnencryptedAccount()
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
            let unavailable = (error as? DatabaseUnavailable) ?? DatabaseUnavailable(.openFailed)
            setDatabaseUnavailable(unavailable)
            // It was opened as an ordinary database, but is this account's sealed one: 1.0
            // dropped the setting from the list (issue #81). Retry cannot change that, and
            // nothing is opened on the key alone. "Sign in again" confirms the account with
            // its server, puts the setting back and opens the database sealed
            // (``adopt(_:problem:)``). That is the complete sign-in, also when only the Access
            // session ended. The credentials may still work: the account's status stays.
            if unavailable.problem == .openFailed, launchExposure == .allowed,
                manager.hasLostEncryption(account) == true
            {
                gate.markEncryptionUnconfirmed()
            }
        }
    }

    private func setDatabaseUnavailable(_ unavailable: DatabaseUnavailable?) {
        if databaseUnavailable != unavailable { databaseUnavailable = unavailable }
        if gate.databaseUnavailable != unavailable { gate.databaseUnavailable = unavailable }
        if unavailable != nil { onConnectedAccountsChange?() }
    }

    private func setOpeningDatabase(_ isOpening: Bool) {
        if isOpeningDatabase != isOpening { isOpeningDatabase = isOpening }
        if gate.isOpeningDatabase != isOpening { gate.isOpeningDatabase = isOpening }
    }

    private func close() -> ClosedAccount {
        connection?.pause(because: .offline)
        connection = nil
        if manager.allowsMultipleAccounts, let account, account.account.encryptionEnabled != true,
            let live = repository as? LiveRepository
        {
            let held = lingering[account.id, default: []].filter { $0.repository != nil }
            lingering[account.id] = held + [WeakRepository(repository: live)]
        }
        let closeOpened = running?.opened.close
        // Stop inactive requests immediately, even for sign-out and access changes that
        // bypass the server picker. Finish closing the stores before any is reopened.
        for store in Array(reminderStores.values) { retire(store) }
        let closed = ClosedAccount(
            reminders: closingReminderStores.values.map(\.task), sync: running?.stop(), opening: opening?.task,
            closeOpened: closeOpened)
        #if canImport(CryptoKit) && canImport(CommonCrypto)
        opened?.encryptedSession?.unlocking?.recovery.invalidate()
        blockedEditID = nil
        blockedGroupID = nil
        disclosurePrompt?.close()
        disclosurePrompt = nil
        #endif
        encryptedStatusObservation?.cancel()
        encryptedStatusObservation = nil
        if encryptedSessionStatus != nil { encryptedSessionStatus = nil }
        encryptedSessionWasUnlocked = false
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
        // The error of a sync that was told of the encryption is the one of an expired token.
        if opened?.ordinaryCheck?.takeReportedEncryption() == true { manager.recordReportedEncryption(of: id) }
        manager.markNeedsSignIn(id, because: error)
        // Nothing learned with the credential that stopped working counts later.
        opened?.ordinaryCheck?.reset(signedIn: false)
        account?.status = status
        refreshEnrolledAccounts()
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
        return BlockedEditReview(
            id: id, title: String(task.title.prefix(160)), isTitle: offer.proposal.isTitle,
            isRevokedShared: offer.proposal.isRevokedShared, text: text)
    }

    /// The button confirms a specific, previously reviewed edit, never the latest one.
    public func discardBlockedEdit(_ review: BlockedEditReview) async -> Bool {
        guard let gate = opened?.encryptedSession, gate.owner == account?.id, gate.reviewableEdit?.id == review.id,
            let transport = gate.unlocking
        else { return false }
        let discarded = (try? await transport.discardBlockedEdit(review.id)) == true
        guard opened?.encryptedSession === gate else { return false }
        showBlockedChanges(of: gate)
        if discarded { await sync.refresh() }
        return discarded
    }

    /// Keeps sync from starting anything by itself while the changes offered as `id` are
    /// reviewed. Every exchange withdraws the offer (``BlockedEditRecovery``), so the poll
    /// alone would close the review after 30 s. The user's own sync still runs and still
    /// invalidates the review, and nothing about the checks before a discard changes.
    ///
    /// Lasts until the returned hold ends, and in every window only while `id` is offered:
    /// another offer, a discard, a lock or closing the account ends it too. Unless the account
    /// closed, sync then catches up at once.
    /// - Returns: `nil` when `id` is not offered or nothing syncs.
    public func holdAutomaticSync(reviewing id: UUID) async -> SyncHold? {
        guard blockedEditID == id || blockedGroupID == id else { return nil }
        return await sync.hold()
    }

    /// Everything that would be discarded with the group `id`, read only once the user asks.
    public func reviewBlockedGroup(_ id: UUID) async -> BlockedGroupReview? {
        guard let gate = opened?.encryptedSession, gate.owner == account?.id, gate.reviewableGroup?.id == id,
            let transport = gate.unlocking,
            let review = try? await transport.reviewBlockedGroup(id), !Task.isCancelled,
            opened?.encryptedSession === gate, gate.reviewableGroup?.id == id
        else { return nil }
        return review
    }

    /// Discards exactly the group the user reviewed, or nothing.
    public func discardBlockedGroup(_ review: BlockedGroupReview) async -> Bool {
        guard let gate = opened?.encryptedSession, gate.owner == account?.id,
            gate.reviewableGroup?.id == review.id, let transport = gate.unlocking
        else { return false }
        let discarded = (try? await transport.discardBlockedGroup(review.id)) == true
        guard opened?.encryptedSession === gate else { return false }
        showBlockedChanges(of: gate)
        if discarded { await sync.refresh() }
        return discarded
    }

    private func showBlockedChanges(of gate: EncryptedSessionTransport) {
        let edit = gate.reviewableEdit?.id
        let group = gate.reviewableGroup?.id
        guard blockedEditID != edit || blockedGroupID != group else { return }
        if blockedEditID != edit { blockedEditID = edit }
        if blockedGroupID != group { blockedGroupID = group }
        // A pause offers one edit or one group: any open review was of what is gone now.
        sync.endHolds()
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
        encryptedSessionWasUnlocked = false
        guard let gate else {
            if encryptedSessionStatus != nil { encryptedSessionStatus = nil }
            return
        }
        encryptedSessionStatus = gate.currentStatus
        noteUnlock()
        showBlockedChanges(of: gate)
        let statuses = gate.statuses()
        encryptedStatusObservation = Task { [weak self] in
            for await _ in statuses {
                guard !Task.isCancelled, let self, self.running === session else { return }
                // Not the one received: ``updateEncryptedSessionStatus()`` may have been ahead of it.
                self.takeOver(gate.currentStatus, of: gate)
            }
        }
    }

    private func takeOver(_ status: EncryptedSessionStatus, of gate: EncryptedSessionTransport) {
        if !contentExposure.showsAccountContent(at: status) { disclosurePrompt?.cancel() }
        showBlockedChanges(of: gate)
        guard encryptedSessionStatus != status else { return }
        encryptedSessionStatus = status
        noteUnlock()
        onEncryptedSessionStatusChange?()
    }

    /// An exchange gets as far as either status only with a key of this session.
    private func noteUnlock() {
        switch encryptedSessionStatus {
        case .unlocked, .transferPaused: encryptedSessionWasUnlocked = true
        case nil, .verifying, .ordinary, .locked, .blocked: break
        }
    }
}
#endif

extension AccountSession {
    /// Takes over the encrypted session's status now. After a sync run it otherwise arrives a
    /// moment later, and a background refresh would go on with the one from before the run.
    func updateEncryptedSessionStatus() {
        #if canImport(CryptoKit) && canImport(CommonCrypto)
        guard let gate = opened?.encryptedSession else { return }
        takeOver(gate.currentStatus, of: gate)
        #endif
    }
}

extension AccountSession {
    public var canShowCombinedLists: Bool {
        guard let account, account.status == .active, account.account.encryptionEnabled == false,
            contentExposure == .allowed, repository != nil, manager.isStoreAvailable,
            !isChangingServer, !isInTransition, !gate.isRenewingSignIn
        else { return false }
        return enrolledAccounts.count > 1
    }

    /// Each account can deliver rows while another one is still loading.
    public func followCombinedLists(
        _ list: CombinedTaskList, servers: [StoredAccount],
        receive: @escaping @MainActor @Sendable (RouteOwner, CombinedServer) -> Void
    ) async {
        await withDiscardingTaskGroup { group in
            for server in servers {
                group.addTask {
                    await self.followCombinedList(list, on: server) { result in
                        receive(.account(server.id), result)
                    }
                }
            }
        }
    }

    /// The caller owns the subscription and cancels it on a query or session change.
    /// No account is selected, opened for writing or synced on behalf of this view.
    func followCombinedList(
        _ list: CombinedTaskList, on server: StoredAccount,
        receive: @MainActor (CombinedServer) -> Void
    ) async {
        let owner = RouteOwner.account(server.id)
        let active = account?.id
        let original = repository as AnyObject?
        func eligible() -> Bool {
            canShowCombinedLists && account?.id == active && repository as AnyObject? === original
                && server.status == .active && server.account.encryptionEnabled == false
                && enrolledAccounts.contains(server) && manager.accounts.contains(server)
        }
        guard eligible(), let user = server.account.userID, !user.isEmpty else {
            receive(CombinedServer(owner: owner))
            return
        }
        var live = server.id == active ? repository : nil
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        if live == nil { live = combinedFixtures[server.id] }
        #endif
        if let live {
            let updates = CombinedServer.updates(list, repository: live, owner: owner, live: server.id == active)
            for await (result, date) in updates {
                guard !Task.isCancelled else { return }
                guard eligible() else {
                    receive(CombinedServer(owner: owner))
                    return
                }
                receive(result.synced(at: date))
            }
            return
        }
        guard let url = manager.databaseURL(for: server.id),
            url.deletingLastPathComponent().lastPathComponent == server.id.rawValue
        else {
            receive(CombinedServer(owner: owner))
            return
        }
        do {
            repeat {
                guard eligible() else { break }
                let cached = try await CombinedServer.cached(list, at: url, owner: owner, user: user)
                try Task.checkCancellation()
                guard eligible() else { break }
                receive(cached.server)
                guard list == .today || list == .upcoming else { return }
                try await Task.sleep(for: .seconds(max(1, cached.next.timeIntervalSinceNow)))
            } while !Task.isCancelled
        } catch is CancellationError {
            return
        } catch {}
        if !Task.isCancelled { receive(CombinedServer(owner: owner)) }
    }
}

// MARK: - The other connected servers: reminders, capture and their outboxes (issue #60)

/// One ordinary repository per inactive account. It has no UI, live stream, draft store or
/// foreground scheduler. Reminders, capture, sending and a notification button share it and its
/// engine, so the database is never open twice.
@MainActor
private final class ConnectedReminderStore {
    let owner: StoredAccount
    let connection: PausableTransport
    let opening: Task<OpenedRepository?, Never>
    var actions: [ObjectIdentifier: ReminderResponseHandler] = [:]
    private var exchanges: [SharedExchange] = []
    private var isStopped = false
    private var writes = 0
    private var drained: [CheckedContinuation<Void, Never>] = []

    /// A write that was accepted before ``stop()``. ``close()`` waits for it.
    func write<T>(_ work: @MainActor () async throws -> T) async rethrows -> T {
        writes += 1
        defer {
            writes -= 1
            if writes == 0 {
                let waiting = drained
                drained.removeAll()
                for continuation in waiting { continuation.resume() }
            }
        }
        return try await work()
    }

    init(
        owner: StoredAccount, connection: PausableTransport,
        open: @escaping @MainActor () async throws -> OpenedRepository
    ) {
        self.owner = owner
        self.connection = connection
        opening = Task { try? await open() }
    }

    /// Exchanges with the server once.
    /// - Parameter sendsNew: Something was just stored. A run on its way may have read the outbox
    ///   before that, so another one follows it (``SyncEngine/syncFollowingContinuations(manual:)``).
    func exchange(_ target: SyncTarget, sendsNew: Bool) async {
        guard !isStopped, !Task.isCancelled else { return }
        let exchange: SharedExchange
        if !sendsNew, let running = exchanges.last, running.enter() {
            exchange = running
        } else {
            exchange = SharedExchange(target)
            _ = exchange.enter()
            exchanges.append(exchange)
        }
        await exchange.wait()
        exchanges.removeAll { $0 === exchange }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        connection.pause(because: .offline)
        for action in actions.values { action.follow(nil, account: nil) }
        actions.removeAll()
        opening.cancel()
        for exchange in exchanges { exchange.task.cancel() }
    }

    func close() async {
        stop()
        if writes > 0 { await withCheckedContinuation { drained.append($0) } }
        for exchange in exchanges { await exchange.task.value }
        if let opened = await opening.value {
            await opened.sync?.cancelScheduledRuns()
            await opened.close?()
            try? await (opened.repository as? LiveRepository)?.closeForUpgrade()
        }
    }
}

extension AccountSession {
    /// The accounts whose reminder notifications stay, the foreground account's always. An ended
    /// Access session (``AccountStatus/accessExpired``) comes and goes: what is scheduled for the
    /// account stays then, but nothing of it is read, written or sent before the new login. A
    /// rejected token can mean that its profile is another one now, so its notifications go.
    public var connectedReminderAccounts: Set<AccountID> {
        Set(enrolledAccounts.filter { $0.status != .tokenRejected || $0.id == account?.id }.map(\.id))
    }

    public var hasOtherReminderAccounts: Bool {
        enrolledAccounts.contains { $0.id != account?.id && $0.status == .active }
    }

    /// An encrypted inactive account is always locked: switching servers ended the only session
    /// that could have held its key. So is one that was reported as encrypted and can still be read:
    /// its reminders would name its tasks.
    public var lockedReminderAccounts: Set<AccountID> {
        let connected = connectedReminderAccounts
        return Set(
            enrolledAccounts.compactMap { server in
                guard connected.contains(server.id), server.isWithheldFromExtensions else { return nil }
                if server.id == account?.id {
                    let access = notificationPrivacy.access(for: server.id)
                    guard access == .locked || access == .waiting else { return nil }
                }
                return server.id
            })
    }

    /// Whether the database of `server`, which is not open, may be read and written, and its
    /// outbox sent, now. Only for an account that is known to have no encryption and that needs
    /// no new sign-in, and never while an account opens or closes.
    private func mayUseForReminders(_ server: StoredAccount) -> Bool {
        guard !isChangingServer, !isInTransition, !isOpeningDatabase,
            launchExposure == .allowed, manager.isStoreAvailable, manager.allowsMultipleAccounts,
            server.status == .active, server.account.encryptionEnabled == false,
            let user = server.account.userID, !user.isEmpty, account?.id != server.id,
            manager.currentAccount?.id != server.id, manager.accounts.contains(server),
            enrolledAccounts.contains(server)
        else { return false }
        return true
    }

    /// The data folder of an enrolled account that is not open. It does not depend on the open
    /// account, because there may be none. `nil` without files on this device.
    func closedDataFolder(of server: AccountID) -> AccountDataFolder? {
        guard server != account?.id, let folder = manager.dataFolder(for: server),
            folder.url.lastPathComponent == server.rawValue
        else { return nil }
        return folder
    }

    private func reminderStore(for server: StoredAccount) async -> ConnectedReminderStore? {
        // Its last store may still be writing or closing.
        while let closing = closingReminderStores[server.id] { await closing.task.value }
        guard !Task.isCancelled, mayUseForReminders(server) else { return nil }
        // Another sign-in, server or access than the one it was opened with.
        if let stale = reminderStores[server.id], stale.owner != server {
            await retire(stale).value
            return await reminderStore(for: server)
        }
        let store: ConnectedReminderStore
        if let existing = reminderStores[server.id] {
            store = existing
        } else {
            let channel = channels.transport.independentChannel()
            guard let client = manager.client(for: server, transport: channel),
                let url = closedDataFolder(of: server.id)?.database
            else { return nil }
            store = ConnectedReminderStore(owner: server, connection: channel) { [weak self, opener] in
                let opened =
                    switch opener {
                    case let .atOnce(open): try open(server, client, url)
                    case let .inBackground(open): try await open(server, client, url)
                    }
                self?.followEncryptionReports(of: server.id, by: opened.ordinaryCheck)
                return opened
            }
            reminderStores[server.id] = store
        }
        let result = await store.opening.value
        guard reminderStores[server.id] === store else { return nil }
        guard result != nil, mayUseForReminders(server) else {
            await retire(store).value
            return nil
        }
        return store
    }

    /// Takes `store` out of use at once. The returned task ends when its accepted writes are
    /// stored and its database is closed.
    @discardableResult
    private func retire(_ store: ConnectedReminderStore) -> Task<Void, Never> {
        let account = store.owner.id
        if reminderStores[account] === store { reminderStores[account] = nil }
        store.stop()
        let previous = closingReminderStores[account]?.task
        let id = UUID()
        let task = Task { @MainActor [weak self] in
            await previous?.value
            await store.close()
            guard let self, self.closingReminderStores[account]?.id == id else { return }
            self.closingReminderStores[account] = nil
        }
        closingReminderStores[account] = (id, task)
        return task
    }

    /// One writer and one sync engine for inactive capture and notification actions.
    /// The caller validates the selected workspace before handing over a command. A switch
    /// detaches the store immediately, then waits for accepted writes before reopening it.
    func withInactiveRepository<T>(
        for server: StoredAccount, _ work: @MainActor (any Repository) async throws -> T
    ) async throws -> T {
        guard let store = await reminderStore(for: server), let opened = await store.opening.value,
            reminderStores[server.id] === store, mayUseForReminders(server), !Task.isCancelled
        else { throw IntentCaptureUnavailable() }
        return try await store.write { try await work(opened.repository) }
    }

    /// Asks the server of `account`, open or not, which workspaces it has now (issue #60). A server
    /// takes a task for a workspace that was deleted, and the task then shows in the account's
    /// default Inbox. So this comes before a task without a project goes to any other workspace.
    ///
    /// One exchange with this account only, also with reminders off. It keeps to the server's
    /// `Retry-After`. It ends after ``workspaceCheckLimit``, and at once when the open account changes.
    ///
    /// - Returns: `true` once an answer is stored, so the list on this device is the server's.
    ///   `false` without one: a workspace on the list may be gone.
    func hasCurrentWorkspaces(_ account: StoredAccount) async -> Bool {
        #if DEBUG && (os(macOS) || (os(iOS) && targetEnvironment(simulator)))
        if combinedFixtures[account.id] != nil { return true }
        #endif
        let isOpen = account.id == self.account?.id
        guard !isChangingServer, !isInTransition,
            let opened = isOpen ? opened : await reminderStore(for: account)?.opening.value
        else { return false }
        // Nothing syncs here: the list has no server that could have changed it (tests).
        guard opened.sync != nil, let live = opened.repository as? LiveRepository else { return true }
        let before = await live.syncEngine.answersStored
        await wait(atMost: workspaceCheckLimit) { [self] in
            if isOpen { await sync.refresh(manual: false) } else { await exchange(with: account, sendsNew: true) }
        }
        return await live.syncEngine.answersStored > before
    }

    /// Waits for `work` until it ends, `limit` is over, the open account begins to change or the
    /// caller is cancelled. What still runs then is cancelled and not waited for.
    private func wait(atMost limit: Duration, for work: @escaping @MainActor () async -> Void) async {
        let (ended, end) = AsyncStream.makeStream(of: Never.self)
        let running = Task {
            await work()
            end.finish()
        }
        let timer = Task {
            try? await Task.sleep(for: limit)
            end.finish()
        }
        withObservationTracking {
            _ = (isChangingServer, isInTransition)
        } onChange: {
            end.finish()
        }
        for await _ in ended {}
        running.cancel()
        timer.cancel()
    }

    /// Sends what was just stored in `target`, an account that is not open, whether reminders are
    /// on or not. The foreground account's scheduler cannot do that. Nothing happens once that
    /// account opened, signed out or has another database: `target` must be the very repository
    /// that took the task.
    public func sendInactiveCapture(_ target: IntentTarget) async {
        guard case let .account(id) = target.owner, let store = reminderStores[id],
            let opened = await store.opening.value, reminderStores[id] === store,
            target.isSame(as: IntentTarget(repository: opened.repository, owner: target.owner))
        else { return }
        await exchange(with: store.owner, sendsNew: true)
    }

    /// Sends what waits in the outboxes of the accounts that are not open (issue #60): a task from
    /// Siri or the share sheet, or a change made before the switch. An account with nothing to send
    /// is not opened for it and gets no request.
    public func sendInactiveChanges() async {
        await withDiscardingTaskGroup { group in
            for server in enrolledAccounts where mayUseForReminders(server) {
                group.addTask {
                    guard await self.hasInactiveChanges(server) else { return }
                    await self.exchange(with: server, sendsNew: false)
                }
            }
        }
    }

    /// Whether an account that is not open could be sent to now (``sendInactiveChanges()``).
    var maySendInactiveChanges: Bool { enrolledAccounts.contains(where: mayUseForReminders) }

    /// The app's own exchange with the accounts that are not open: with all of them while this
    /// device schedules reminders, else only with those that have something to send.
    public func refreshInactiveAccounts(for reminders: ReminderSettingsModel) async {
        guard hasOtherReminderAccounts else { return }
        if reminders.preferences.isEnabled {
            await reminders.refreshAuthorization()
            guard !Task.isCancelled else { return }
            if reminders.schedulesReminders { return await refreshConnectedReminders() }
        }
        await sendInactiveChanges()
    }

    /// Stops what the engines of the accounts that are not open would run by themselves: the
    /// background time is up. What waits stays in their outboxes.
    func cancelInactiveScheduledRuns() async {
        for store in reminderStores.values { await store.opening.value?.sync?.cancelScheduledRuns() }
    }

    private func hasInactiveChanges(_ server: StoredAccount) async -> Bool {
        if let store = reminderStores[server.id] {
            return await (store.opening.value?.repository as? LiveRepository)?.hasChangesToSend() ?? false
        }
        guard closingReminderStores[server.id] == nil, let user = server.account.userID,
            let url = closedDataFolder(of: server.id)?.database
        else { return false }
        return await LiveRepository.hasChangesToSend(at: url, user: user)
    }

    /// The open account already has its own source, including its unlock and title policy.
    public func connectedReminderSources() async -> [AccountID: any ReminderSource] {
        var sources: [AccountID: any ReminderSource] = [:]
        for server in enrolledAccounts {
            guard let store = await reminderStore(for: server),
                let opened = await store.opening.value, reminderStores[server.id] === store
            else { continue }
            sources[server.id] = RepositoryReminderSource(repository: opened.repository)
        }
        return sources.filter { id, _ in
            guard let store = reminderStores[id] else { return false }
            return mayUseForReminders(store.owner)
        }
    }

    func handleInactiveReminder(
        _ response: ReminderNotificationResponse, owner: AccountID, with handler: ReminderResponseHandler
    ) async -> ReminderResponseOutcome {
        guard owner != account?.id, connectedReminderAccounts.contains(owner),
            let server = enrolledAccounts.first(where: { $0.id == owner })
        else { return .ignored(.otherAccount) }
        if lockedReminderAccounts.contains(owner) {
            handler.followLocked(owner, isDecided: true)
            return await handler.handle(response)
        }
        guard let store = await reminderStore(for: server), let opened = await store.opening.value,
            reminderStores[owner] === store, mayUseForReminders(server)
        else {
            guard owner != account?.id, connectedReminderAccounts.contains(owner) else {
                return .ignored(.otherAccount)
            }
            return await handler.handleUnavailable(response, of: owner)
        }
        let key = ObjectIdentifier(handler)
        store.actions[key] = handler
        defer { store.actions[key] = nil }
        // Every change of one button is stored before the database closes for a switch.
        handler.storing = { work in await store.write(work) }
        handler.follow(opened.repository, account: owner) { [weak self] in
            await self?.exchange(with: server, sendsNew: true)
        }
        return await handler.handle(response)
    }

    /// Refresh only ordinary accounts with an established identity. The same profile checks
    /// as in the foreground run before the first exchange. A failed login affects only its owner.
    public func refreshConnectedReminders() async {
        await withDiscardingTaskGroup { group in
            for server in enrolledAccounts where mayUseForReminders(server) {
                group.addTask { await self.exchange(with: server, sendsNew: false) }
            }
        }
    }

    /// Exchanges once with an account that is not open, and takes it out of use when its server
    /// asks for a new sign-in.
    private func exchange(with server: StoredAccount, sendsNew: Bool) async {
        guard let store = await reminderStore(for: server),
            let opened = await store.opening.value, let target = opened.sync,
            !Task.isCancelled, reminderStores[server.id] === store, mayUseForReminders(server)
        else { return }
        await store.exchange(target, sendsNew: sendsNew)
        guard let live = opened.repository as? LiveRepository, let error = try? await live.statusSnapshot().lastError,
            error.requiresSignIn, reminderStores[server.id] === store, mayUseForReminders(server)
        else { return }
        _ = manager.markNeedsSignIn(server.id, because: error)
        // Before the accounts are published: whoever follows them asks for the stores again.
        let closing = retire(store)
        refreshEnrolledAccounts()
        await closing.value
    }
}
