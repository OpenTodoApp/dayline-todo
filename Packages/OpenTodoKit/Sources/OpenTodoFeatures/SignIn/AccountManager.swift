import Foundation
import OpenTodoAPI
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import Synchronization

/// Why storing or reading an account failed. Never carries a secret.
public enum AccountStorageError: Error, Hashable, Sendable {
    /// The Keychain refused (for example: the device was not unlocked since it started).
    case credentials(CredentialStoreError)
    /// The account list could not be read or written.
    case registry

    /// The build is signed without the entitlements the Keychain needs (a Mac Release
    /// build without a provisioning profile, security review S10): a signing error, not
    /// something the user can fix by trying again.
    public var isSigningProblem: Bool {
        if case let .credentials(error) = self { return error.isMissingEntitlement }
        return false
    }
}

/// What a finished sign-in is to the accounts already stored (``AccountManager/enrolment(of:)``,
/// issue #53): which of ``AccountManager/add(_:)`` and ``AccountManager/renew(_:with:)`` it
/// is for.
public enum AccountEnrolment: Hashable, Sendable {
    /// Nobody stored: ``AccountManager/add(_:)`` gives it an ID and an empty data folder of
    /// its own.
    case new
    /// The stored account with this ID, by the same server and the same confirmed OpenTodo
    /// user ID: ``AccountManager/renew(_:with:)`` keeps its ID, local data and unsent
    /// changes. Adding it again is refused.
    case renewal(AccountID)
    /// Nothing says whether it is a stored account of the same server: the sign-in or that
    /// account has no OpenTodo user ID (security review S18). It is neither added, which
    /// could enrol the same user twice, nor renewed, which could hand one user's unsent
    /// changes to another.
    case unconfirmed
}

/// Why ``AccountManager`` refused to add, renew or select an account (issue #53). Nothing
/// was changed.
public enum AccountChangeError: Error, Hashable, Sendable {
    /// ``AccountManager/add(_:)`` without ``AccountManager/allowsMultipleAccounts``.
    case multipleAccountsDisabled
    /// The sign-in is the stored account with this ID: renew it instead.
    case alreadyEnrolled(AccountID)
    /// The sign-in's identity, or that of a stored account on its server, is not
    /// confirmed (``AccountEnrolment/unconfirmed``).
    case unconfirmedIdentity
    /// No account with that ID is stored.
    case unknownAccount
    /// The sign-in is not the account it was meant to renew: another server or another
    /// OpenTodo user.
    case differentAccount
    /// The account list cannot be read (``AccountManager/isStoreAvailable``), so nothing
    /// says who is stored already.
    case storeUnavailable
    /// Another confirmed user of the same server is stored under this ID. The server's Access
    /// login web data is shared, so the app offers one account per server
    /// (``AccountManager/enrol(_:)``).
    case serverInUse(AccountID)
    /// The change could not be written, and was taken back (``AccountManager/enrol(_:)``,
    /// ``AccountManager/switchCurrent(to:)``).
    case notStored(AccountStorageError)
}

/// Stores accounts and their credentials, and runs what changes them: sign-in, the
/// Cloudflare Access re-login after an expired session, "needs sign-in" from sync, and
/// sign-out (docs/architecture.md, "Authentication and access"; issue #16).
///
/// - The account list (no secrets) lives in an ``AccountRegistry``; the OpenTodo token and
///   the Access credential live in the ``CredentialStore`` (the Keychain), keyed by the
///   account's ``AccountID``.
/// - Each account's local data lives in its ``AccountDataFolder``, `<dataDirectory>/<account
///   ID>/`: the SQLite store, the Quick Add draft and the iPhone's ledger of Watch commands.
///   Sign-out deletes that folder (issue #123).
/// - **One account per device by default** (owner decision D7, issue #154): a sign-in as another
///   OpenTodo user (``isAnotherAccount(_:)``, only possible through the token flow of "Sign
///   in again") replaces the stored account after the app's warning, and sign-out leaves no
///   account. A second account left by an earlier build is forgotten at launch.
/// - **More than one account only when enabled** (``allowsMultipleAccounts``, issue #53;
///   ``LiveAccounts`` enables it for ordinary sessions, issue #54): ``add(_:)`` enrols a
///   further account, ``renew(_:with:)`` stores new credentials for a stored one, ``select(_:)`` changes which one the UI shows and
///   ``remove(_:)`` deletes exactly one. None of them touches another account's
///   credentials, data folder or unsent changes, and ``store(_:)`` and ``beginSignOut(_:)``
///   stop signing other accounts out. Accounts an earlier build left behind in a
///   single-account list are still discarded, never adopted.
/// - **Older builds cannot prune enrolled accounts** (``AccountListFormat``): while more
///   than one account is stored, the list is written in a format that builds from before
///   issue #53 cannot read, so their launch finds the store unavailable and deletes
///   nothing. A build with multi-account storage disabled treats that format the same
///   way. With one account or none the list is written as before.
/// - **The same account only with a confirmed identity** (security review S18): a new
///   sign-in keeps the stored account's ID, and with it the local data and unsent changes,
///   only when both sides name the same non-empty OpenTodo user ID on the same server. An
///   unknown ID on either side is another account.
/// - **Sign-out is recorded first** (security review S02): ``beginSignOut(_:)`` takes the
///   account off the list and writes a ``PendingSignOut`` before anything is deleted;
///   ``finishPendingSignOuts()`` deletes and clears the record. What could not be deleted
///   stays on record and is tried again at the next launch and before the next account is
///   stored. An account on record is never opened again.
/// - **A confirmed sign-out is finished only with proof** (issue #81): confirming retires the
///   account for the extensions for good, just before the sign-out is recorded.
///   ``confirmSignOut(_:)`` puts the confirmation on the list before that. A launch that finds
///   it *and* the retirement finishes the sign-out: nothing was saved for the account since,
///   and no build has opened it. With either one alone nothing is deleted. The account stays,
///   and ``hasInterruptedSignOut(of:)`` says that the user has to be asked again. While the
///   retirement can't be read, the account store is unavailable.
/// - **Local data stays out of backups** (security review S07, owner decision 2026-12-11:
///   "start clean"): the data directory, and with it every account's database, outbox,
///   drafts and Watch ledger, is marked as excluded from backup when the manager starts
///   and before an account is stored. A restore to a new device brings no local copy and
///   no unsent changes; the credentials never leave the device anyway.
/// - **An account list that cannot be read is an unavailable store** (security review
///   S03, ``isStoreAvailable``): the launch shows no account, deletes nothing as left over
///   and never writes the list or the Keychain, so the stored account is intact when the
///   list can be read again. It is read again by itself (``reloadStore()``: when the app
///   becomes active, when the device is unlocked, before a sign-in is stored).
/// - **A Keychain that cannot be read says nothing about the token** (issue #387): the
///   account's clients send no request until it can be read (``AccountAuth``), nothing is
///   marked as rejected, and ``credentialsProblem(for:)`` says why.
/// - **A stored "token rejected" is checked once more** (``recheckRejectedToken(_:)``): a
///   token that is in the Keychain and that the server accepts makes the account active
///   again, so one wrong verdict does not last until the user pastes the token again.
/// - **A sign-in that could not be stored is never deleted as left over**: its data folder
///   is marked (``AccountDataFolder/unsavedSignIn``), kept by later launches, and handed
///   back to the same user's next sign-in.
public final class AccountManager: Sendable {
    /// Deletes an account's data folder; deleting a folder that is not there succeeds.
    public typealias RemoveFolder = @Sendable (URL) throws -> Void

    /// ``RemoveFolder`` on the disk.
    public static let removeFolderFromDisk: RemoveFolder = { url in
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }

    /// Keeps a folder out of the device's backups (iCloud and computer backups; Time
    /// Machine on the Mac).
    public typealias ExcludeFromBackup = @Sendable (URL) throws -> Void

    /// ``ExcludeFromBackup`` on the disk: `URLResourceValues.isExcludedFromBackup`. Does
    /// nothing where there are no such backups (Linux).
    public static let excludeFromBackupOnDisk: ExcludeFromBackup = { url in
        #if canImport(Darwin)
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
        #endif
    }

    /// What the extensions' shared folder says about an account's retirement
    /// (`SharedContainer.retirement(of:)`).
    package typealias RetirementCheck = @Sendable (AccountID) -> SharedContainer.Retirement

    private struct State {
        var list: AccountList
        var auths: [AccountID: AccountAuth] = [:]
        var isAvailable: Bool
        /// The signed-out accounts whose credentials or folder the last try could not delete.
        var undeleted: Set<AccountID> = []
        /// A sign-out is in memory only: the stored list still names the account.
        var signOutIsUnwritten = false
        /// Accounts whose sign-out the user confirmed before this launch, without proof that it
        /// went on: they stay until the user is asked again.
        var unsettledSignOuts: Set<AccountID> = []
        /// The last error of the Keychain, for diagnostics.
        var lastCredentialError: CredentialStoreError?
        /// When this launch last heard that an account is encrypted now: a sign-in that asked its
        /// server before that says nothing against it.
        var encryptionReportedAt: [AccountID: ContinuousClock.Instant] = [:]
    }

    /// `false` when the account list could not be read at launch: no account is shown,
    /// nothing is deleted as left over, and neither the list nor the Keychain is written.
    /// ``reloadStore()`` reads it again; a sign-in that still finds it unavailable works in
    /// memory only.
    public var isStoreAvailable: Bool { state.withLock { $0.isAvailable } }

    /// Whether more than one account may be stored (issue #53). Off by default: one
    /// account per device (owner decision D7), exactly as before. The live app's ordinary
    /// sessions turn it on (``LiveAccounts``).
    public let allowsMultipleAccounts: Bool

    private let registry: any AccountRegistry
    private let credentials: any CredentialStore
    private let presenter: (any AccessLoginPresenter)?
    private let browserPresenter: (any AccessLoginPresenter)?
    private let transport: any HTTPTransport
    private let environment: ClientEnvironment
    private let dataDirectory: URL?
    private let removeFolder: RemoveFolder
    private let excludeFromBackup: ExcludeFromBackup
    /// Signposts of the launch's steps, and the launch measurement's durations (audit R8).
    private let launchSteps: AccountLaunchSteps
    private let retirement: RetirementCheck
    // A profile change spans several state accesses and Keychain operations. Serialize
    // the whole check-and-write without holding the state mutex across those calls.
    // Always acquire this lock before the state mutex, never across an await.
    private let profileChange = NSLock()
    private let state: Mutex<State>

    /// Loads the account list and checks the current account's credentials: a missing
    /// token marks it `tokenRejected`, a missing or expired Access credential (mode B)
    /// `accessExpired`. A Keychain that cannot be read yet (before the first unlock) changes
    /// nothing: only an item that is known to be missing counts (issue #387). Credentials
    /// of accounts no longer in the list (left behind, for example,
    /// by a deleted app whose Keychain items survived) are deleted, and so are their data
    /// folders, but only when the list could be read (``isStoreAvailable``).
    ///
    /// A sign-out that did not finish (``PendingSignOut``) is finished first: its account
    /// stays off the list whatever the file says, and its credentials, data folder and
    /// Access login web data are deleted again.
    ///
    /// Only the current account is kept (issue #154): a second account that an earlier
    /// build stored (the token flow returned another user, or sign-out made an older account
    /// current) is taken off the list, so its credentials and data folder go with the
    /// orphans. The current account and its data are never touched.
    ///
    /// - Parameters:
    ///   - presenter: the Access login in the app's web view.
    ///   - browserPresenter: the Access login in the system browser ("mode T", issue #115),
    ///     used for "Sign in again" when the account last signed in there.
    ///   - transport: for the Access re-login's check; not paused.
    ///   - dataDirectory: the folder that holds one folder of local data per account;
    ///     `nil` keeps no files (tests).
    ///   - removeFolder: deletes a data folder (tests: a deletion that fails).
    ///   - excludeFromBackup: keeps the data directory out of backups (tests: a recorder).
    ///   - allowsMultipleAccounts: stores more than one account (issue #53). Until the app
    ///     enables it, every launch keeps one account per device.
    public convenience init(
        registry: any AccountRegistry,
        credentials: any CredentialStore,
        presenter: (any AccessLoginPresenter)?,
        browserPresenter: (any AccessLoginPresenter)? = nil,
        transport: any HTTPTransport,
        environment: ClientEnvironment = .live,
        dataDirectory: URL? = nil,
        removeFolder: @escaping RemoveFolder = AccountManager.removeFolderFromDisk,
        excludeFromBackup: @escaping ExcludeFromBackup = AccountManager.excludeFromBackupOnDisk,
        allowsMultipleAccounts: Bool = false
    ) {
        self.init(
            registry: registry, credentials: credentials, presenter: presenter, browserPresenter: browserPresenter,
            transport: transport, environment: environment, dataDirectory: dataDirectory, removeFolder: removeFolder,
            excludeFromBackup: excludeFromBackup, allowsMultipleAccounts: allowsMultipleAccounts,
            launchSteps: .signposts)
    }

    /// The same, with `launchSteps` timing the launch's steps (the launch measurement,
    /// audit R8; the public initializer uses signposts only), and `retirement` saying which
    /// accounts are retired for the extensions (the live app). Without it nothing proves a
    /// retirement, so no confirmed sign-out is finished at a launch.
    package init(
        registry: any AccountRegistry,
        credentials: any CredentialStore,
        presenter: (any AccessLoginPresenter)?,
        browserPresenter: (any AccessLoginPresenter)? = nil,
        transport: any HTTPTransport,
        environment: ClientEnvironment = .live,
        dataDirectory: URL? = nil,
        removeFolder: @escaping RemoveFolder = AccountManager.removeFolderFromDisk,
        excludeFromBackup: @escaping ExcludeFromBackup = AccountManager.excludeFromBackupOnDisk,
        allowsMultipleAccounts: Bool = false,
        launchSteps: AccountLaunchSteps,
        retirement: @escaping RetirementCheck = { _ in .unknown }
    ) {
        self.registry = registry
        self.credentials = credentials
        self.presenter = presenter
        self.browserPresenter = browserPresenter
        self.transport = transport
        self.environment = environment
        self.dataDirectory = dataDirectory
        self.removeFolder = removeFolder
        self.excludeFromBackup = excludeFromBackup
        self.allowsMultipleAccounts = allowsMultipleAccounts
        self.launchSteps = launchSteps
        self.retirement = retirement
        let loaded = launchSteps.measure(.registry) {
            Self.loadList(
                from: registry, allowingMultipleAccounts: allowsMultipleAccounts, retirement: retirement)
        }
        state = Mutex(
            State(
                list: loaded?.list ?? AccountList(), isAvailable: loaded != nil,
                unsettledSignOuts: loaded?.unsettled ?? []))
        // Existing installs too: the folder an earlier build created is marked at every launch.
        launchSteps.measure(.backupExclusion) { keepDataOutOfBackups(creating: false) }
        launchSteps.measure(.credentials) { checkCurrentAccount() }
        // Only with a list that was read: an unreadable one must not cost credentials or data.
        if loaded != nil { launchSteps.measure(.cleanup) { finishLaunch() } }
    }

    /// `list` without the accounts whose sign-out is on record: they are never opened again.
    private static func withoutSignedOut(_ list: AccountList) -> AccountList {
        var list = list
        let signedOut = Set(list.pendingSignOuts.map(\.id))
        guard !signedOut.isEmpty else { return list }
        list.accounts.removeAll { signedOut.contains($0.id) }
        if let current = list.currentID, signedOut.contains(current) { list.currentID = nil }
        return list
    }

    /// The stored list, without the accounts that are signed out, or `nil` when the store is
    /// unavailable: the registry cannot read it, a confirmed sign-out cannot be judged now
    /// (``settleConfirmedSignOuts(in:retirement:saving:)``), or it holds several enrolled
    /// accounts (``AccountListFormat/multiple``) while this launch keeps one account per device.
    /// Such a list is left exactly as it is rather than trimmed: its accounts were enrolled on
    /// purpose, and their unsent changes are not this launch's to delete.
    private static func loadList(
        from registry: any AccountRegistry, allowingMultipleAccounts: Bool, retirement: RetirementCheck
    ) -> (list: AccountList, unsettled: Set<AccountID>)? {
        guard let loaded = try? registry.load() else { return nil }
        if loaded.format == .multiple, !allowingMultipleAccounts { return nil }
        return settleConfirmedSignOuts(
            in: withoutSignedOut(loaded), retirement: retirement,
            saving: { (try? registry.save($0)) != nil })
    }

    /// Decides what becomes of the sign-outs that were confirmed and then interrupted
    /// (``AccountList/confirmedSignOuts``), before any account is shown.
    ///
    /// - **Retired:** the sign-out goes on. Its account is put on record as signed out. When
    ///   that can't be written, the confirmation stays on disk and the next launch gets here again.
    /// - **Not retired:** it stopped before it changed anything, and the extensions could still
    ///   save for the account. The account stays, `unsettled`.
    /// - **Can't be read now:** `nil`. The account is neither shown nor deleted until it can.
    /// - **Unknown:** the account stays, `unsettled`, but only once the confirmation is off the
    ///   disk (else `nil`): what the user does in it from now on was never warned about, so a
    ///   later launch must not finish this sign-out.
    private static func settleConfirmedSignOuts(
        in loaded: AccountList, retirement: RetirementCheck, saving save: (AccountList) -> Bool
    ) -> (list: AccountList, unsettled: Set<AccountID>)? {
        guard !loaded.confirmedSignOuts.isEmpty else { return (loaded, []) }
        var list = loaded
        var unsettled: Set<AccountID> = []
        var needsSaving = false
        for id in loaded.confirmedSignOuts {
            guard let account = list[id] else { continue }
            switch retirement(id) {
            case .retired:
                signOut(account, in: &list)
            case .notRetired:
                unsettled.insert(id)
            case .unreadable:
                return nil
            case .unknown:
                unsettled.insert(id)
                needsSaving = true
            }
        }
        list.confirmedSignOuts = []
        if list.current == nil { list.currentID = nil }
        if list.accounts.count <= 1 { list.format = .single }
        guard save(list) || !needsSaving else { return nil }
        return (list, unsettled)
    }

    /// What a launch does with a list that was read: the accounts an earlier build left
    /// behind discarded, unfinished sign-outs finished, nothing left over.
    private func finishLaunch() {
        discardLegacyAccounts()
        retryPendingSignOuts(sparing: nil)
        removeOrphanedCredentials()
        removeOrphanedDataFolders()
    }

    /// Reads the account list again after a launch that could not (``isStoreAvailable``),
    /// and then does what the launch would have done. Only while this launch has no
    /// account of its own: one signed in meanwhile is kept, in memory, until the app is
    /// opened again.
    /// - Returns: whether the store is available now.
    @discardableResult
    public func reloadStore() -> Bool {
        if isStoreAvailable { return true }
        // Before the list is read, which can write it (a confirmed sign-out).
        guard accounts.isEmpty else { return false }
        let loaded = launchSteps.measure(.registry) {
            Self.loadList(
                from: registry, allowingMultipleAccounts: allowsMultipleAccounts, retirement: retirement)
        }
        guard let loaded else { return false }
        let adopted = state.withLock { state -> Bool in
            guard !state.isAvailable, state.list.accounts.isEmpty else { return state.isAvailable }
            state.list = loaded.list
            state.unsettledSignOuts = loaded.unsettled
            state.isAvailable = true
            state.undeleted = []
            return true
        }
        guard adopted else { return false }
        launchSteps.measure(.credentials) { checkCurrentAccount() }
        launchSteps.measure(.cleanup) { finishLaunch() }
        return true
    }

    /// Marks the data directory as excluded from backup (security review S07). Before an
    /// account is stored it is created first (`creating`), so everything the account keeps
    /// in it is covered from the first file on; a launch marks the one that is there. A
    /// failure changes nothing else; the next launch marks it again.
    private func keepDataOutOfBackups(creating: Bool) {
        guard let dataDirectory else { return }
        if creating {
            try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        }
        guard FileManager.default.fileExists(atPath: dataDirectory.path) else { return }
        try? excludeFromBackup(dataDirectory)
    }

    // MARK: - Reading

    /// The account the UI shows, if any.
    public var currentAccount: StoredAccount? { state.withLock { $0.list.current } }

    /// Every stored account.
    public var accounts: [StoredAccount] { state.withLock { $0.list.accounts } }

    #if canImport(CryptoKit)
    /// Where `account` keeps its key for sealed shares (issue #81); `nil` for an account that is
    /// not signed in here, so that nothing is stored for one whose sign-out deletes its items.
    /// Also `nil` while the account list can't be read (``isStoreAvailable``): the Keychain is
    /// not written then, and the next launch would take the key of an account in memory only
    /// for left over, with every share sealed to it lost.
    func shareInboxKeys(for account: AccountID) -> ShareInboxKeyStore? {
        guard isStoreAvailable, accounts.contains(where: { $0.id == account }) else { return nil }
        return ShareInboxKeyStore(credentials: credentials, account: account)
    }
    #endif

    /// Whether a signed-out account's credentials or data could not be deleted yet
    /// (``PendingSignOut``).
    public var hasPendingSignOut: Bool { state.withLock { !$0.list.pendingSignOuts.isEmpty } }

    /// Whether the last try could not delete a signed-out account's credentials or data
    /// folder, or could not take it off the stored list: what the app tells the user about.
    /// (``hasPendingSignOut`` is also `true` for the moment in which only the Access login web
    /// data is still being discarded.)
    public var hasUnfinishedSignOut: Bool { state.withLock { !$0.undeleted.isEmpty || $0.signOutIsUnwritten } }

    /// Whether the stored `account` was being signed out when something interrupted that, and
    /// what is left doesn't prove enough to finish it (issue #81):
    /// - the user confirmed it before this launch, but the account is not known to be retired;
    /// - or the account is retired for the extensions, with no confirmation on record. An earlier
    ///   build left that after a sign-out that was cut short, but also for an account that was
    ///   kept, so it is no proof of a sign-out.
    ///
    /// Nothing of the account is deleted, and a retirement is never taken back. The app says that
    /// the sign-out is not finished; the user finishes it with a new question.
    package func hasInterruptedSignOut(of account: AccountID) -> Bool {
        state.withLock { $0.unsettledSignOuts.contains(account) } || retirement(account) == .retired
    }

    /// The folder of `account`'s local data, or `nil` without a data directory.
    public func dataFolder(for account: AccountID) -> AccountDataFolder? {
        dataDirectory.map { AccountDataFolder(url: $0.appendingPathComponent(account.rawValue, isDirectory: true)) }
    }

    /// Where `account`'s SQLite store lives, or `nil` without a data directory.
    public func databaseURL(for account: AccountID) -> URL? {
        dataFolder(for: account)?.database
    }

    /// The credentials of `account` for its API client. Shared per account, so an Access
    /// re-login reaches every client of that account.
    public func authProvider(for account: AccountID) -> AccountAuth {
        if let existing = state.withLock({ $0.auths[account] }) { return existing }
        // A Keychain that cannot be read is not "no token": the provider reads again before
        // its first request and sends nothing until it can (issue #387).
        let auth = launchSteps.measure(.credentials) {
            AccountAuth(accountID: account, readingFrom: credentials, now: environment.now)
        }
        return state.withLock { state in
            if let existing = state.auths[account] { return existing }
            if let error = auth.readError { state.lastCredentialError = error }
            state.auths[account] = auth
            return auth
        }
    }

    /// Why `account`'s credentials could not be read from the Keychain, while they still
    /// cannot (before the first unlock, a Keychain that refuses); `nil` once they are
    /// known. The account's clients send no request until then.
    public func credentialsProblem(for account: AccountID) -> CredentialStoreError? {
        let error = authProvider(for: account).readError
        if let error { state.withLock { $0.lastCredentialError = error } }
        return error
    }

    /// Reads `account`'s credentials again after a try that could not.
    /// - Returns: whether they are known now.
    @discardableResult
    public func retryCredentials(for account: AccountID) -> Bool {
        let auth = authProvider(for: account)
        let known = auth.reloadIfNeeded()
        if let error = auth.readError { state.withLock { $0.lastCredentialError = error } }
        return known
    }

    /// The Keychain's last error in this launch (its `OSStatus`, never a secret), for
    /// Settings › Copy Diagnostics; `nil` when every call worked.
    public var lastCredentialError: CredentialStoreError? { state.withLock { $0.lastCredentialError } }

    /// The API client of `account` over `transport` (the app passes its pausable one). A
    /// rejection of a credential that a sign-in replaced while the request was on its way is
    /// not taken for one of the new credential (``RenewedCredentialTransport``).
    package func client(for account: StoredAccount, transport: any HTTPTransport) -> OpenTodoClient? {
        profileChange.lock()
        defer { profileChange.unlock() }
        guard let stored = state.withLock({ $0.list[account.id] }),
            stored.account.server == account.account.server,
            let server = ServerConfiguration(baseURL: stored.account.server.url)
        else { return nil }
        let auth = authProvider(for: account.id)
        return OpenTodoClient(
            server: server, transport: RenewedCredentialTransport(transport, auth: auth), auth: auth,
            environment: environment)
    }

    /// Whether storing `result` would replace the current account (issue #154): it signed
    /// in to another server, as another OpenTodo user, or without a user ID that confirms
    /// it is the same one (``hasUnconfirmedIdentity(_:)``, security review S18). `false`
    /// without a current account. The app warns before it replaces.
    public func isAnotherAccount(_ result: SignInResult) -> Bool {
        guard let current = currentAccount else { return false }
        return !Self.isSameAccount(current.account, result.account)
    }

    /// Whether `result` counts as another account (``isAnotherAccount(_:)``) only because
    /// nothing confirms who it is: the same server, but the stored account or the sign-in
    /// has no OpenTodo user ID (a profile stored by an early build, an answer of
    /// `GET /api/v1/me` without `user.id`). The app words its question for that.
    public func hasUnconfirmedIdentity(_ result: SignInResult) -> Bool {
        guard let current = currentAccount, current.account.server == result.account.server else { return false }
        return Self.confirmedUserID(current.account) == nil || Self.confirmedUserID(result.account) == nil
    }

    /// Records the OpenTodo user ID that `account`'s own repository learned from the server
    /// while its credentials worked (`AccountIdentity`, issue #159), so a profile stored
    /// without one has a confirmed identity at its next sign-in. Changes nothing when the
    /// account already has an ID, or `userID` is empty.
    /// - Returns: the account as stored now, or `nil` when nothing changed.
    @discardableResult
    public func confirmIdentity(of account: AccountID, userID: String) -> StoredAccount? {
        guard !userID.isEmpty else { return nil }
        let changed = state.withLock { state -> StoredAccount? in
            guard var stored = state.list[account], Self.confirmedUserID(stored.account) == nil else { return nil }
            stored.account.userID = userID
            state.list[account] = stored
            return stored
        }
        if changed != nil { persist() }
        return changed
    }

    /// Records that `account` is not encrypted, for one stored before
    /// ``SignedInAccount/encryptionEnabled`` existed (issue #54): `nil` becomes `false`, and
    /// nothing else ever changes, so `true` stays `true`.
    ///
    /// It also ends ``StoredAccount/encryptionReported`` once a new sign-in made the account
    /// active again without saying whether it is still encrypted. Otherwise a reported account is
    /// active only while the Keychain can't say what the report means for it
    /// (``recordReportedEncryption(of:keepingStatus:)``). `profile` is newer than the report either
    /// way: the client's check starts anew with both.
    ///
    /// `profile` is what the account's own ordinary client was told before a request
    /// (``OrdinaryAccountCheck``). It has to name the stored account's server and its
    /// confirmed user ID, and the account must not wait for a sign-in. A list that cannot
    /// be written leaves the account as it was; the next check tries again.
    /// - Returns: the account as stored now, or `nil` when nothing changed.
    package func confirmUnencrypted(_ profile: OrdinaryProfile, of account: AccountID) -> StoredAccount? {
        // Sign-ins change the flag under this lock, so none can record `true` meanwhile.
        profileChange.lock()
        defer { profileChange.unlock() }
        guard let stored = state.withLock({ $0.list[account] }), stored.status == .active,
            stored.account.encryptionEnabled == nil
                || (stored.account.encryptionEnabled == false && stored.encryptionReported == true),
            stored.account.server.url == profile.server.baseURL,
            Self.confirmedUserID(stored.account) == profile.userID,
            commit({ list in
                list[account]?.account.encryptionEnabled = false
                list[account]?.encryptionReported = nil
            })
        else { return nil }
        return state.withLock { $0.list[account] }
    }

    /// Records that `account`, open as an ordinary one, is encrypted now: its server explicitly
    /// said so to a request with the account's credentials (``StoredAccount/encryptionReported``).
    /// It needs a new sign-in from here on, and only that one can lift the report. Nothing about
    /// the database, the outbox or the keys changes.
    ///
    /// A list that cannot be written keeps the report for this launch and takes it along with its
    /// next write.
    /// - Parameter keepingStatus: records the report alone, so only the account's lists and names go.
    ///   For an entry that may have lost that the account is encrypted, while the Keychain can't say
    ///   (``hasLostEncryption(_:)``): what it needs is decided once it can.
    /// - Returns: whether the account is stored and was not known to be encrypted.
    @discardableResult
    package func recordReportedEncryption(of account: AccountID, keepingStatus: Bool = false) -> Bool {
        profileChange.withLock { markReportedEncryption(of: account, keepingStatus: keepingStatus) }
    }

    /// ``recordReportedEncryption(of:keepingStatus:)`` for a caller that holds `profileChange`.
    @discardableResult
    private func markReportedEncryption(of account: AccountID, keepingStatus: Bool = false) -> Bool {
        let now = environment.now()
        let (applies, changed) = state.withLock { state -> (Bool, Bool) in
            guard var stored = state.list[account], stored.account.encryptionEnabled != true else {
                return (false, false)
            }
            state.encryptionReportedAt[account] = ContinuousClock.now
            let needsStatus = !keepingStatus && stored.status != .tokenRejected
            guard stored.encryptionReported != true || needsStatus else { return (true, false) }
            stored.encryptionReported = true
            if needsStatus {
                stored.status = .tokenRejected
                stored.statusChange = AccountStatusChange(.sync, errorCode: Self.errorCode(.expired), at: now)
            }
            state.list[account] = stored
            return (true, true)
        }
        if changed { persist() }
        return applies
    }

    /// Whether the entry of `account` lost that the account is encrypted (issue #81): it does
    /// not say (``SignedInAccount/encryptionEnabled`` is `nil`), but the Keychain holds the key
    /// of this account's own sealed database (`CredentialKind.databaseKey`).
    ///
    /// Version 1.0 does not know the setting and drops it whenever it writes the list: with a
    /// new token, and at a launch that finds the Access session expired. The key is only ever
    /// made for an account recorded as encrypted, is stored under its ID and goes with it, so
    /// it says nothing about another account or server. A database that does not open is no
    /// such sign.
    /// - Returns: `nil` when the Keychain cannot say now.
    package func hasLostEncryption(_ account: StoredAccount) -> Bool? {
        guard account.account.encryptionEnabled == nil else { return false }
        do {
            return try credentials.credential(.databaseKey, for: account.id) != nil
        } catch {
            // An item that does not decode is there all the same.
            if error == .unreadable { return true }
            state.withLock { $0.lastCredentialError = error }
            return nil
        }
    }

    // MARK: - Changing

    /// Stores a finished sign-in and makes it the current, and only, account.
    ///
    /// A sign-in to the account already stored for the same server with the same,
    /// non-empty user ID keeps that account's ID, so its local data and unsent changes stay.
    /// Another account (``isAnotherAccount(_:)``, which includes one whose identity nothing
    /// confirms) gets a new ID and replaces the stored one: the stored one is signed out
    /// (``PendingSignOut``), so its entry, credentials and data folder are deleted before
    /// the new credentials are stored, and its unsent changes are never sent with them. The
    /// app signs the old account out first, after its warning (``AccountSession``), so this
    /// is the safety net that keeps one account per device.
    ///
    /// An account whose ID is kept keeps `true` for ``SignedInAccount/encryptionEnabled``
    /// once it was seen encrypted, whatever the new sign-in reports (issue #81). It gets it
    /// back when 1.0 dropped it from the list (``hasLostEncryption(_:)``).
    ///
    /// What an earlier sign-out could not delete is deleted first.
    ///
    /// Both credentials are stored as accepted: the sign-in's `GET /api/v1/me` answered 2xx
    /// with them. The Access credential's expiry is read from its JWT.
    ///
    /// The account is usable even when storing fails (a refusing Keychain): it is then kept
    /// in memory for this launch, and `problem` says what could not be written. With an
    /// unavailable store (``isStoreAvailable``) nothing is written at all.
    ///
    /// With several accounts allowed (``allowsMultipleAccounts``) nobody is signed out: a
    /// stored account's sign-in is renewed, anything else is stored next to the others
    /// under a new ID. ``add(_:)`` and ``renew(_:with:)`` are the entry points that also
    /// refuse a duplicate or an unconfirmed identity.
    @discardableResult
    public func store(_ result: SignInResult) -> (account: StoredAccount, problem: AccountStorageError?) {
        profileChange.lock()
        defer { profileChange.unlock() }
        let existing = state.withLock { state -> StoredAccount? in
            let existing = state.list.accounts.first { Self.isSameAccount($0.account, result.account) }
            // With several accounts allowed, nobody is signed out for a sign-in.
            if !allowsMultipleAccounts {
                Self.signOut(state.list.accounts.filter { $0.id != existing?.id }, in: &state)
            }
            return existing
        }
        return write(result, as: existing, selecting: true)
    }

    /// Stores `result`'s credentials and profile: under `existing`'s ID, or under the ID of
    /// the same user's sign-in that could not be stored, or under a new one. `selecting`
    /// makes it the current account.
    private func write(
        _ result: SignInResult, as existing: StoredAccount?, selecting: Bool
    ) -> (account: StoredAccount, problem: AccountStorageError?) {
        let (stored, token, access) = prepare(result, as: existing)
        authProvider(for: stored.id).update(token: token, access: access)
        let multiple = allowsMultipleAccounts
        let place: (inout AccountList) -> Void = { list in
            if multiple {
                Self.place(stored, in: &list)
            } else {
                list.accounts = [stored]
                list.confirmedSignOuts = []
            }
            if selecting { list.currentID = stored.id }
        }
        guard isStoreAvailable else {
            state.withLock { place(&$0.list) }
            // In memory only. Its folder is marked, so the launch that can read the list
            // again does not delete it, with its unsent changes, as left over.
            markUnsavedSignIn(stored)
            return (stored, .registry)
        }
        var problem: AccountStorageError?
        do {
            try setCredentials(token: token, access: access, for: stored.id)
        } catch {
            problem = .credentials(error)
        }
        do {
            try update(place)
            if multiple {
                // On the list now: no longer an unsaved sign-in. Other users' stay.
                removeUnsavedMark(of: stored.id)
            } else {
                // On the list now: no longer an unsaved sign-in, and nobody else's is kept.
                removeUnsavedSignIns(sparing: nil)
            }
        } catch {
            problem = problem ?? error
            markUnsavedSignIn(stored)
        }
        return (stored, problem)
    }

    /// What `result` is stored as, and its credentials; writes neither. What an earlier
    /// sign-out left goes first, and the new account's own server keeps its login web data.
    private func prepare(
        _ result: SignInResult, as existing: StoredAccount?
    ) -> (stored: StoredAccount, token: StoredCredential, access: StoredCredential?) {
        let now = environment.now()
        // The replaced account and whatever an earlier sign-out left go before the new
        // credentials are stored.
        if hasPendingSignOut {
            persist()
            retryPendingSignOuts(sparing: result.account.server)
        }
        // The new account's folder is created in a directory that is out of the backups.
        keepDataOutOfBackups(creating: true)
        var account = result.account
        if account.connectionMode == .accessLogin, account.accessLoginRoute == nil {
            account.accessLoginRoute = existing?.account.accessLoginRoute
        }
        // The same user's earlier sign-in that could not be stored gets its folder back.
        let reclaimed = existing == nil ? unsavedSignIn(of: account) : nil
        let id = existing?.id ?? reclaimed?.id ?? .generate()
        // A folder that is kept keeps what was known about its account's encryption: once
        // seen encrypted, its database is never taken for an ordinary one (issue #81).
        var known = existing?.account.encryptionEnabled ?? reclaimed?.encryptionEnabled
        if let existing {
            // "Not encrypted" from before the latest report is no answer to it: the flow can stay open
            // for long before the user finishes it.
            if account.encryptionEnabled == false,
                let reportedAt = state.withLock({ $0.encryptionReportedAt[existing.id] }),
                result.askedAt.map({ $0 > reportedAt }) != true
            {
                account.encryptionEnabled = nil
            }
            switch hasLostEncryption(existing) {
            case true?: known = true
            case false?: break
            // It may have been seen encrypted, so "not encrypted" is not recorded either.
            case nil: if account.encryptionEnabled == false { account.encryptionEnabled = nil }
            }
        }
        // Only an answer settles a report. Without one, or while it can't be recorded, the account's
        // names stay out of the widgets.
        let reported = account.encryptionEnabled == nil ? existing?.encryptionReported : nil
        account.encryptionEnabled = Self.encryptionEnabled(signedIn: account.encryptionEnabled, known: known)
        let stored = StoredAccount(
            id: id, account: account, status: .active, signedInAt: existing?.signedInAt ?? now,
            statusChange: AccountStatusChange(.signedIn, at: now), encryptionReported: reported)
        let token = StoredCredential(value: result.credentials.apiToken.revealedValue, acceptedAt: now)
        let access = result.credentials.access.flatMap { Self.storedAccess($0, acceptedAt: now) }
        return (stored, token, access)
    }

    /// Adds or updates `account` on a list of several: from the second account on, in the
    /// format older builds cannot prune. A sign-in outdates a sign-out confirmed before it.
    private static func place(_ account: StoredAccount, in list: inout AccountList) {
        list[account.id] = account
        list.confirmedSignOuts.removeAll { $0 == account.id }
        if list.accounts.count > 1 { list.format = .multiple }
    }

    private func setCredentials(
        token: StoredCredential?, access: StoredCredential?, for account: AccountID
    ) throws(CredentialStoreError) {
        do {
            if let token {
                try credentials.setCredential(token, .openTodoToken, for: account)
            } else {
                try credentials.removeCredential(.openTodoToken, for: account)
            }
            if let access {
                try credentials.setCredential(access, .accessToken, for: account)
            } else {
                try credentials.removeCredential(.accessToken, for: account)
            }
        } catch {
            state.withLock { $0.lastCredentialError = error }
            throw error
        }
    }

    private func removeUnsavedMark(of account: AccountID) {
        guard let folder = dataFolder(for: account) else { return }
        try? FileManager.default.removeItem(at: folder.unsavedSignIn)
    }

    // MARK: - Several accounts (issue #53)

    /// What `result` is to the stored accounts: new, a stored one's renewal, or unconfirmed
    /// (``AccountEnrolment``). Unlike ``isAnotherAccount(_:)`` it looks at every stored
    /// account, not only the current one.
    public func enrolment(of result: SignInResult) -> AccountEnrolment {
        let accounts = self.accounts
        if let match = accounts.first(where: { Self.isSameAccount($0.account, result.account) }) {
            return .renewal(match.id)
        }
        let onServer = accounts.filter { $0.account.server == result.account.server }
        guard !onServer.isEmpty else { return .new }
        let unconfirmed =
            Self.confirmedUserID(result.account) == nil
            || onServer.contains { Self.confirmedUserID($0.account) == nil }
        return unconfirmed ? .unconfirmed : .new
    }

    /// Enrols `result` as a further account and selects it. Needs
    /// ``allowsMultipleAccounts``.
    ///
    /// The account gets a new ID and with it an empty data folder: it never takes over a
    /// stored account's ID, database or unsent changes. (Only the folder of the same
    /// confirmed user's own sign-in that could not be stored is handed back, as in
    /// ``store(_:)``.) No other account's entry, credentials or data are touched.
    ///
    /// Refused, with nothing changed, when the sign-in is a stored account
    /// (``AccountChangeError/alreadyEnrolled(_:)``: renew it), when nothing confirms that
    /// it is not (``AccountChangeError/unconfirmedIdentity``), and when the account list
    /// cannot be read while this launch already has an account
    /// (``AccountChangeError/storeUnavailable``).
    ///
    /// From the second account on the list is written in the format older builds cannot
    /// prune (``AccountListFormat/multiple``). When that write fails, the account works
    /// from memory for this launch and `problem` says so, as in ``store(_:)``.
    @discardableResult
    public func add(
        _ result: SignInResult
    ) throws(AccountChangeError) -> (account: StoredAccount, problem: AccountStorageError?) {
        profileChange.lock()
        defer { profileChange.unlock() }
        guard allowsMultipleAccounts else { throw .multipleAccountsDisabled }
        reloadStore()
        switch enrolment(of: result) {
        case let .renewal(id): throw .alreadyEnrolled(id)
        case .unconfirmed: throw .unconfirmedIdentity
        case .new: break
        }
        guard isStoreAvailable || accounts.isEmpty else { throw .storeUnavailable }
        return write(result, as: nil, selecting: true)
    }

    /// Why `result` cannot be stored next to the accounts there are (issue #54): nothing
    /// confirms that it is not one of them, or its server has another user's account
    /// already. `nil` for a stored account's own new sign-in and for a new server.
    package func conflict(of result: SignInResult) -> AccountChangeError? {
        switch enrolment(of: result) {
        case .renewal: return nil
        case .unconfirmed: return .unconfirmedIdentity
        case .new:
            return accounts.first { $0.account.server == result.account.server }.map { .serverInUse($0.id) }
        }
    }

    /// Stores `result` next to the accounts there are, all or nothing, and selects it: a new
    /// server's account (``add(_:)``), or the new sign-in of exactly the stored account it
    /// is (``renew(_:with:)``), which keeps its ID, data and unsent changes.
    ///
    /// Unlike those two it needs a confirmed user ID, keeps one account per server
    /// (``conflict(of:)``), and never leaves a half-stored account in memory: when the
    /// Keychain or the list refuses, the credentials are put back as they were, the
    /// selection stays, and ``AccountChangeError/notStored(_:)`` is thrown. No other
    /// account is touched either way.
    package func enrol(_ result: SignInResult) throws(AccountChangeError) -> (account: StoredAccount, isNew: Bool) {
        profileChange.lock()
        defer { profileChange.unlock() }
        guard allowsMultipleAccounts else { throw .multipleAccountsDisabled }
        guard reloadStore() else { throw .storeUnavailable }
        guard Self.confirmedUserID(result.account) != nil else { throw .unconfirmedIdentity }
        if let conflict = conflict(of: result) { throw conflict }
        let existing = accounts.first { Self.isSameAccount($0.account, result.account) }
        // What a refusal puts back. Unreadable credentials could not be, so nothing is tried.
        var old: (token: StoredCredential?, access: StoredCredential?)
        do {
            if let existing {
                old.token = try credentials.credential(.openTodoToken, for: existing.id)
                old.access = try credentials.credential(.accessToken, for: existing.id)
            }
        } catch {
            state.withLock { $0.lastCredentialError = error }
            throw .notStored(.credentials(error))
        }
        let (stored, token, access) = prepare(result, as: existing)
        do {
            try setCredentials(token: token, access: access, for: stored.id)
        } catch {
            // Should this fail too, a new account's leftovers go at the next launch.
            try? setCredentials(token: old.token, access: old.access, for: stored.id)
            throw .notStored(.credentials(error))
        }
        let written = commit { list in
            Self.place(stored, in: &list)
            list.currentID = stored.id
        }
        guard written else {
            try? setCredentials(token: old.token, access: old.access, for: stored.id)
            throw .notStored(.registry)
        }
        // Its clients use the new credentials only now that they are stored.
        authProvider(for: stored.id).update(token: token, access: access)
        removeUnsavedMark(of: stored.id)
        return (stored, existing == nil)
    }

    /// ``select(_:)``, but all or nothing: a selection that cannot be written is not made,
    /// so the account on screen and the one the next launch opens never differ.
    package func switchCurrent(to account: AccountID) throws(AccountChangeError) -> StoredAccount {
        profileChange.lock()
        defer { profileChange.unlock() }
        guard isStoreAvailable else { throw .storeUnavailable }
        guard let selected = state.withLock({ $0.list[account] }) else { throw .unknownAccount }
        guard commit({ $0.currentID = account }) else { throw .notStored(.registry) }
        checkCurrentAccount()
        return state.withLock { $0.list[account] } ?? selected
    }

    /// Stores a new sign-in of the stored `account`: its credentials and profile, under the
    /// same ID, so its local data and unsent changes stay. Does not change which account
    /// is selected, and touches no other account.
    ///
    /// Only for the same server and the same confirmed OpenTodo user ID (security review
    /// S18). Anything else is refused with nothing changed:
    /// ``AccountChangeError/unconfirmedIdentity`` when one side has no user ID,
    /// ``AccountChangeError/differentAccount`` otherwise.
    @discardableResult
    public func renew(
        _ account: AccountID, with result: SignInResult
    ) throws(AccountChangeError) -> (account: StoredAccount, problem: AccountStorageError?) {
        profileChange.lock()
        defer { profileChange.unlock() }
        guard let stored = state.withLock({ $0.list[account] }) else { throw .unknownAccount }
        guard Self.isSameAccount(stored.account, result.account) else {
            let unconfirmed =
                stored.account.server == result.account.server
                && (Self.confirmedUserID(stored.account) == nil || Self.confirmedUserID(result.account) == nil)
            throw unconfirmed ? .unconfirmedIdentity : .differentAccount
        }
        return write(result, as: stored, selecting: false)
    }

    /// Makes the stored `account` the one the UI shows, and checks its credentials as a
    /// launch does for the current account. Deletes nothing and changes no other account.
    /// - Returns: the account, and `.registry` when the selection could not be written; it
    ///   then holds for this launch only.
    @discardableResult
    public func select(
        _ account: AccountID
    ) throws(AccountChangeError) -> (account: StoredAccount, problem: AccountStorageError?) {
        profileChange.lock()
        defer { profileChange.unlock() }
        let selected = state.withLock { state -> StoredAccount? in
            guard let stored = state.list[account] else { return nil }
            state.list.currentID = account
            return stored
        }
        guard let selected else { throw .unknownAccount }
        let written = persist()
        checkCurrentAccount()
        return (state.withLock { $0.list[account] } ?? selected, written ? nil : .registry)
    }

    /// Removes `account` and nothing else: ``beginRemoval(_:)``, then
    /// ``finishPendingSignOuts()``. The caller has shown the account's unsent changes
    /// (``UnsentChanges``) and closed its repository.
    /// - Returns: whether everything of `account` was deleted; `false` leaves it on record
    ///   (``PendingSignOut``) for the next launch. Every other account is intact either way.
    @discardableResult
    public func remove(_ account: AccountID) async -> Bool {
        beginRemoval(account)
        await finishPendingSignOuts()
        return state.withLock { !$0.list.pendingSignOuts.contains { $0.id == account } }
    }

    /// The first half of removing one account, done at once: `account` is taken off the
    /// list and recorded as signed out (``PendingSignOut``), and that is written before
    /// this returns, so an interrupted deletion is finished at the next launch and the
    /// account is never opened again (security review S02).
    ///
    /// Every other account keeps its entry, credentials and data. When `account` was the
    /// current one, none is current afterwards: another is shown only by ``select(_:)``.
    /// - Returns: whether the record was written (see ``beginSignOut(_:)``).
    @discardableResult
    public func beginRemoval(_ account: AccountID) -> Bool {
        profileChange.lock()
        defer { profileChange.unlock() }
        let known = state.withLock { state in
            guard let stored = state.list[account] else {
                return state.list.pendingSignOuts.contains { $0.id == account }
            }
            Self.signOut([stored], in: &state)
            return true
        }
        if known { expireContentKeys(of: [account]) }
        return known && persistSignOut()
    }

    // MARK: - Sign-ins that could not be stored

    /// What ``AccountDataFolder/unsavedSignIn`` holds: who signed in. No secret.
    private struct UnsavedSignIn: Codable {
        var server: ServerAddress
        var userID: String?
        /// ``SignedInAccount/encryptionEnabled`` of the sign-in; `nil` in marks written
        /// before issue #81.
        var encryptionEnabled: Bool?
    }

    /// Marks `account`'s data folder as belonging to a sign-in that is not on the stored
    /// list. Best effort: without the mark the folder is deleted as left over, as before.
    private func markUnsavedSignIn(_ account: StoredAccount) {
        guard let folder = dataFolder(for: account.id),
            let data = try? JSONEncoder().encode(
                UnsavedSignIn(
                    server: account.account.server, userID: account.account.userID,
                    encryptionEnabled: account.account.encryptionEnabled))
        else { return }
        try? FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        try? data.write(to: folder.unsavedSignIn, options: .atomic)
    }

    /// The marked data folders (``markUnsavedSignIn(_:)``) and who each belongs to.
    private func unsavedSignIns() -> [(id: AccountID, folder: AccountDataFolder, owner: UnsavedSignIn?)] {
        guard let dataDirectory,
            let folders = try? FileManager.default.contentsOfDirectory(
                at: dataDirectory, includingPropertiesForKeys: nil)
        else { return [] }
        return folders.compactMap { url in
            let folder = AccountDataFolder(url: url)
            guard let data = try? Data(contentsOf: folder.unsavedSignIn) else { return nil }
            return (
                AccountID(rawValue: url.lastPathComponent), folder,
                try? JSONDecoder().decode(UnsavedSignIn.self, from: data)
            )
        }
    }

    /// The marked folder that belongs to `account`: the same server and the same confirmed
    /// user ID (security review S18: nothing less says it is the same user), with what its
    /// mark knew about the account's encryption.
    private func unsavedSignIn(of account: SignedInAccount) -> (id: AccountID, encryptionEnabled: Bool?)? {
        guard let userID = Self.confirmedUserID(account) else { return nil }
        let pending = Set(state.withLock { $0.list.pendingSignOuts.map(\.id) })
        return unsavedSignIns().first { entry in
            entry.owner?.server == account.server && entry.owner?.userID == userID && !pending.contains(entry.id)
        }.map { ($0.id, $0.owner?.encryptionEnabled) }
    }

    /// Takes the mark off the folders of the accounts on the list and deletes every other
    /// marked folder: after a sign-in was stored (one account per device), and at sign-out,
    /// which leaves nothing of anyone on the device. `sparing` keeps one folder as it is.
    private func removeUnsavedSignIns(sparing: AccountID?) {
        let listed = Set(accounts.map(\.id))
        for entry in unsavedSignIns() where entry.id != sparing {
            if listed.contains(entry.id) {
                try? FileManager.default.removeItem(at: entry.folder.unsavedSignIn)
            } else {
                try? removeFolder(entry.folder.url)
            }
        }
    }

    /// Sign-out leaves no sign-in that could not be stored either: their marked folders
    /// are deleted. The account that is signed in now, if any, keeps its folder.
    ///
    /// With several accounts allowed, removing one account is not signing the device out:
    /// nothing is deleted while another account is stored.
    public func removeUnsavedSignIns() {
        if allowsMultipleAccounts, !accounts.isEmpty { return }
        removeUnsavedSignIns(sparing: currentAccount?.id)
    }

    // MARK: - Needs sign-in

    /// Records that `account` needs a new sign-in because of `error` (from sync). Does
    /// nothing for errors that need none, or when the account is already marked.
    /// - Returns: the account's new status, or `nil` when nothing changed.
    @discardableResult
    public func markNeedsSignIn(_ account: AccountID, because error: AppError) -> AccountStatus? {
        guard let status = AccountStatus(signInError: error) else { return nil }
        return setStatus(status, of: account, because: .sync, error: error) ? status : nil
    }

    /// What the check of a stored "token rejected" found (``recheckRejectedToken(_:)``).
    public enum TokenRecheck: Hashable, Sendable {
        /// The server accepted the token: the account is active again.
        case accepted
        /// The verdict stands: no token is stored, or the server turned it down again.
        case rejected
        /// The server accepted the token, but the account's entry lost that the account is
        /// encrypted (``AccountManager/hasLostEncryption(_:)``). Nothing was changed: only a new
        /// sign-in confirms the encryption.
        case encryptionUnconfirmed
        /// Nothing was learned (offline, the Keychain cannot be read, Access wants a
        /// login): worth another try later.
        case undecided
    }

    /// Checks an account that is stored as `tokenRejected` once more (issue #387): with a
    /// token in the Keychain, `GET /api/v1/me` is asked with it (and the account's Access
    /// credential). A 2xx for a token that may sync makes the account active again.
    ///
    /// A status that was stored wrongly (a Keychain that could not be read was taken for a
    /// missing token by an earlier build) so heals at the next launch instead of lasting
    /// until the user pastes the token again. A token that was turned down for its scope
    /// is not asked about: `me` answers such a token too. Nor is an account that was reported as
    /// encrypted (``StoredAccount/encryptionReported``), whatever the server would say now, unless
    /// its entry may have lost that it is (``hasLostEncryption(_:)``).
    ///
    /// The request goes over the manager's transport, which follows no redirect, to the
    /// account's own server only.
    public func recheckRejectedToken(_ account: AccountID) async -> TokenRecheck {
        guard let stored = state.withLock({ $0.list[account] }), stored.status == .tokenRejected,
            let server = ServerConfiguration(baseURL: stored.account.server.url)
        else { return .undecided }
        if stored.statusChange?.errorCode == Self.errorCode(.insufficientScope) { return .rejected }
        // An entry that may have lost the encryption still has to be told apart (below).
        if stored.encryptionReported == true, hasLostEncryption(stored) == false { return .rejected }
        let auth = authProvider(for: account)
        guard auth.reloadIfNeeded() else {
            if let error = auth.readError { state.withLock { $0.lastCredentialError = error } }
            return .undecided
        }
        guard let token = auth.currentToken else { return .rejected }
        var providers: [any AuthProvider] = [
            OpenTodoTokenAuth(token: OpenTodoAPI.Secret(token.value), previouslyAccepted: token.wasAccepted)
        ]
        if let access = auth.currentAccess {
            providers.append(CloudflareAccessAuth(.accessToken(OpenTodoAPI.Secret(access))))
        }
        let check = OpenTodoClient(
            server: server, transport: transport, auth: ComposedAuth(providers), retryPolicy: .never,
            environment: environment)
        var isEncryptionLost = false
        do {
            let me = try await check.me()
            if let expected = stored.account.userID, let actual = me.user?.id, expected != actual { return .rejected }
            let lost = hasLostEncryption(stored)
            // Token validity alone cannot resume an ordinary repository after a
            // server-side encryption change. Sign-in must reopen it sealed. While the Keychain
            // can't say whether the entry lost the setting, only the account's lists go.
            if lost != true, me.encryptionEnabled == true, stored.account.encryptionEnabled != true {
                let applies = profileChange.withLock {
                    // Not to an account that was signed in to again meanwhile.
                    isInUse(token.value, by: auth, of: account)
                        && markReportedEncryption(of: account, keepingStatus: lost == nil)
                }
                if lost == false { return applies ? .rejected : .undecided }
            }
            guard TokenScope(serverValue: me.auth?.scope ?? "").canSync else { return .rejected }
            // An entry that lost the setting needs a new sign-in, whatever the server says now.
            // The key can be read only while the device is unlocked, the token before that too:
            // until the Keychain can say, the account is not made active.
            guard let isLost = lost else { return .undecided }
            isEncryptionLost = isLost
        } catch {
            let appError = LiveSignInService.appError(error)
            return AccountStatus(signInError: appError) == .tokenRejected ? .rejected : .undecided
        }
        // Only when nothing else changed the account meanwhile: another token that was stored
        // and rejected while this one was checked stays rejected.
        return profileChange.withLock {
            guard let current = state.withLock({ $0.list[account] }), current.status == .tokenRejected,
                isInUse(token.value, by: auth, of: account)
            else { return .undecided }
            if isEncryptionLost { return .encryptionUnconfirmed }
            // Reported meanwhile, or while the Keychain could not say: only a new sign-in settles it.
            if current.encryptionReported == true { return .rejected }
            setStatus(.active, of: account, because: .recheck)
            return .accepted
        }
    }

    /// The Cloudflare Access login again for an account whose Access session ended, keeping
    /// its OpenTodo token, local data and unsent changes.
    ///
    /// Runs the login web view, then `GET /api/v1/me` with the account's token and the new
    /// Access credential. On success the credential is stored and the account is active.
    /// If OpenTodo no longer accepts the token, the account becomes `tokenRejected` and the
    /// error is thrown. So it does, as `expired`, when the server says that the account is
    /// encrypted now (``recordReportedEncryption(of:keepingStatus:)``): only the complete sign-in opens it
    /// sealed. Throws nothing and changes nothing when the user cancels.
    ///
    /// **The token is the one the account's clients use** (``AccountAuth``), read from the
    /// Keychain only when none is loaded: an account whose sign-in the Keychain could not
    /// keep works for this launch from memory, and a Keychain that cannot be read right now
    /// says nothing about the token. Only a token that is in neither place is missing.
    ///
    /// **A login that hands back the credential that stopped working** is not a new login:
    /// the web view's store of this launch still held the ended session's cookie (or the
    /// browser's session returned the same token). When Access turns that one down again,
    /// the login runs once more in a fresh session, instead of ending at "Sign in again"
    /// every time.
    ///
    /// With `freshSession` ("Sign in with another account" after Access denied the identity
    /// that logged in), the server's login web view data is discarded first, so the login
    /// starts from Access's login page in a new, empty store of the app's own; no browser
    /// cookie is ever used. The check goes over `transport`, which follows no redirect, so
    /// neither credential can be sent to another host.
    ///
    /// The login runs where the account's last one ran (``SignedInAccount/accessLoginRoute``):
    /// the system browser for an account that signed in there, the web view otherwise. In the
    /// browser, `freshSession` uses a private browser session for this one login. When the
    /// user leaves the web view for the browser (``AccessLoginWebResult/continueInBrowser``),
    /// the login goes on there, and once it worked the account signs in there from then on.
    ///
    /// **Only the account and the token the login was for.** When the account was removed or
    /// its token renewed while the login was open or the server was asked, the answer says
    /// nothing about what is stored now: nothing is marked, stored or thrown.
    /// - Returns: `false` when the user closed the login, or when it no longer applies.
    public func reauthenticateAccess(_ account: AccountID, freshSession: Bool = false) async throws(AppError) -> Bool {
        guard let stored = state.withLock({ $0.list[account] }),
            !stored.account.server.usesHTTP,
            var presenter = stored.account.accessLoginRoute == .systemBrowser
                ? browserPresenter ?? presenter : presenter,
            let server = ServerConfiguration(baseURL: stored.account.server.url)
        else { throw .contract() }
        var inBrowser = false
        let auth = authProvider(for: account)
        // What the clients sent until now: the credential that stopped working.
        let ended = auth.currentAccess
        var freshSession = freshSession
        while true {
            let value: Secret
            switch await presenter.logIn(at: stored.account.server, freshSession: freshSession) {
            case let .token(token): value = token
            case .cancelled: return false
            case .continueInBrowser:
                guard let browserPresenter, !inBrowser else { return false }
                (presenter, inBrowser) = (browserPresenter, true)
                continue
            case let .failed(error): throw error
            }
            // Removed while the login was open: a credential that is still to be deleted is
            // not sent any more.
            guard isStored(account, using: auth) else { return false }
            let token: (value: String, wasAccepted: Bool)
            switch tokenInUse(of: account, auth: auth) {
            case let .token(found):
                token = found
            case .missing:
                setStatus(.tokenRejected, of: account, because: .tokenMissing)
                throw .unauthorized
            case .unreadable:
                // The Keychain cannot be read right now: that says nothing about the
                // token, so nothing is marked. The login is tried again later.
                throw .contract()
            }
            let check = OpenTodoClient(
                server: server, transport: transport,
                auth: ComposedAuth(
                    OpenTodoTokenAuth(token: OpenTodoAPI.Secret(token.value), previouslyAccepted: token.wasAccepted),
                    CloudflareAccessAuth(.accessToken(OpenTodoAPI.Secret(value.revealedValue)))),
                retryPolicy: .never, environment: environment)
            let me: MeResponse
            do {
                me = try await check.me()
            } catch {
                let appError = LiveSignInService.appError(error)
                // Checked and marked in one step, so a renewal can't come in between.
                let applies = profileChange.withLock {
                    guard isInUse(token.value, by: auth, of: account) else { return false }
                    if AccountStatus(signInError: appError) == .tokenRejected {
                        setStatus(.tokenRejected, of: account, because: .accessLogin, error: appError)
                    }
                    return true
                }
                guard applies else { return false }
                if !freshSession, value.revealedValue == ended, AccountStatus(signInError: appError) == .accessExpired {
                    freshSession = true
                    continue
                }
                throw appError
            }
            let (known, answered) = (Self.confirmedUserID(stored.account), me.user?.id ?? "")
            let isAnotherUser = known != nil && !answered.isEmpty && known != answered
            if me.encryptionEnabled == true, !isAnotherUser, stored.account.encryptionEnabled != true {
                let lost = hasLostEncryption(stored)
                let applies = profileChange.withLock {
                    lost != true && isInUse(token.value, by: auth, of: account)
                        && markReportedEncryption(of: account, keepingStatus: lost == nil)
                }
                // While the Keychain can't say, only the account's lists go and the login counts.
                if lost == false {
                    guard applies else { return false }
                    throw .expired
                }
            }
            let now = environment.now()
            guard let access = Self.storedAccess(.loginToken(value), acceptedAt: now) else { throw .contract() }
            // The account may have been removed while the browser or server was open.
            let applied = profileChange.withLock {
                guard isInUse(token.value, by: auth, of: account) else { return false }
                // A failed Keychain write still leaves the new credential usable in memory.
                try? credentials.setCredential(access, .accessToken, for: account)
                auth.updateAccess(access, adopting: token)
                if inBrowser { state.withLock { $0.list[account]?.account.accessLoginRoute = .systemBrowser } }
                if !setStatus(.active, of: account, because: .signedIn), inBrowser { persist() }
                return true
            }
            return applied
        }
    }

    /// Whether `account` is still stored and `auth` still the provider its clients use:
    /// `false` once it was removed.
    private func isStored(_ account: AccountID, using auth: AccountAuth) -> Bool {
        state.withLock { $0.list[account] != nil && $0.auths[account] === auth }
    }

    /// Whether what the server said about `token` is about `account` as it is now: it is
    /// still stored, and its clients were not given another token meanwhile.
    private func isInUse(_ token: String, by auth: AccountAuth, of account: AccountID) -> Bool {
        guard isStored(account, using: auth) else { return false }
        return auth.currentToken.map { $0.value == token } ?? true
    }

    /// The OpenTodo token of `account` for the Access re-login's check: the one its clients
    /// send, or the Keychain's when none is loaded.
    private func tokenInUse(of account: AccountID, auth: AccountAuth) -> TokenInUse {
        if let token = auth.currentToken { return .token(token) }
        do {
            guard let stored = try credentials.credential(.openTodoToken, for: account) else { return .missing }
            return .token((stored.value, stored.wasAccepted))
        } catch {
            state.withLock { $0.lastCredentialError = error }
            return .unreadable
        }
    }

    private enum TokenInUse {
        case token((value: String, wasAccepted: Bool))
        /// Neither loaded nor in the Keychain.
        case missing
        /// Not loaded, and the Keychain could not be read.
        case unreadable
    }

    /// Forgets `account`: ``beginSignOut(_:)``, then ``finishPendingSignOuts()``. The
    /// caller has warned about unsent changes and closed the account's repository.
    /// - Returns: whether everything was deleted; `false` leaves a ``PendingSignOut``.
    @discardableResult
    public func signOut(_ account: AccountID) async -> Bool {
        beginSignOut(account)
        return await finishPendingSignOuts()
    }

    /// Puts on the list that the user confirmed signing `account` out, or replacing it with
    /// another account (issue #81). Written before the account is retired for the extensions,
    /// which can't be undone, and cleared by ``beginSignOut(_:)``: a launch after an
    /// interruption in between can then finish the sign-out instead of opening the account.
    ///
    /// Not written in two cases, which must not hold up the sign-out:
    /// - The account is retired already, or that can't be read. Its retirement could not prove
    ///   later that this confirmation was carried out: should retiring it again fail, the user
    ///   goes on working in it, and a launch must not delete that. An interruption then leaves a
    ///   retired account, which is asked about again.
    /// - The account list can't be read (``isStoreAvailable``): it names no account of this launch.
    /// - Returns: `false` when it should be on the list and could not be written. Nothing may be
    ///   retired then, and the account stays signed in.
    package func confirmSignOut(_ account: AccountID) -> Bool {
        guard isStoreAvailable else { return true }
        switch retirement(account) {
        case .retired, .unreadable: return true
        case .notRetired, .unknown: break
        }
        return commit { list in
            guard list[account] != nil, !list.confirmedSignOuts.contains(account) else { return }
            list.confirmedSignOuts.append(account)
        }
    }

    /// `account` could not be retired after all, and the user goes on working in it. Should the
    /// list not be written now, the next change of it does.
    package func withdrawSignOutConfirmation(of account: AccountID) {
        let changed = state.withLock { state -> Bool in
            guard state.list.confirmedSignOuts.contains(account) else { return false }
            state.list.confirmedSignOuts.removeAll { $0 == account }
            return true
        }
        if changed { persist() }
    }

    /// The first half of a sign-out, done at once and without waiting: `account` is taken
    /// off the list and recorded as signed out (``PendingSignOut``), and that is written
    /// before this returns, so a launch after an interruption finishes the deletion instead
    /// of opening the account again (security review S02).
    ///
    /// Sign-out leaves no account (issue #154): it never makes another stored account
    /// current. Should another one still be stored, it is signed out too. With several
    /// accounts allowed (``allowsMultipleAccounts``) only `account` is signed out:
    /// ``beginRemoval(_:)``.
    /// - Returns: whether the record was written. When it was not (the list cannot be
    ///   written), the deletion still runs and ``hasUnfinishedSignOut`` is `true` until the list
    ///   is written. A launch before that finds the account again, and finishes the sign-out
    ///   if it was confirmed and retired (``confirmSignOut(_:)``).
    @discardableResult
    public func beginSignOut(_ account: AccountID) -> Bool {
        if allowsMultipleAccounts { return beginRemoval(account) }
        profileChange.lock()
        defer { profileChange.unlock() }
        let signedOut = state.withLock { state in
            let ids = state.list.accounts.map(\.id)
            Self.signOut(state.list.accounts, in: &state)
            if !state.list.pendingSignOuts.contains(where: { $0.id == account }) {
                state.list.pendingSignOuts.append(PendingSignOut(id: account))
            }
            state.auths[account] = nil
            return ids
        }
        expireContentKeys(of: signedOut + [account])
        return persistSignOut()
    }

    /// The second half of a sign-out: deletes what the device keeps of every account on
    /// record (``PendingSignOut``): its credentials, its local data folder
    /// (``AccountDataFolder``: the database, the Quick Add draft, the Watch command ledger)
    /// and the Access login web view's data for its server. An account whose credentials
    /// and folder are gone comes off the record; one that could not be deleted stays, for
    /// the next launch or the next sign-in. A list that could not be written before is written
    /// again.
    /// - Returns: whether nothing is left on record.
    @discardableResult
    public func finishPendingSignOuts() async -> Bool {
        let (pending, isUnwritten) = state.withLock { ($0.list.pendingSignOuts, $0.signOutIsUnwritten) }
        guard !pending.isEmpty else {
            if isUnwritten { persistSignOut() }
            return true
        }
        let deleted = deleteData(of: pending)
        if let presenter {
            for server in serversToDiscard(pending, sparing: nil) { await presenter.discardSession(for: server) }
        }
        clearPending(deleted)
        return !hasPendingSignOut
    }

    // MARK: - Helpers

    /// What a stored account records about its end-to-end encryption after a sign-in
    /// (``SignedInAccount/encryptionEnabled``, issue #81). `known` is what the account
    /// whose ID and data folder the sign-in keeps recorded until now (`nil` for a new one).
    ///
    /// `true` is sticky: an account once seen encrypted stays encrypted on record even when
    /// the sign-in says `false` or nothing, so a downgrade never makes its database, with
    /// its unsent changes, pass for an ordinary one. Otherwise the sign-in's verified answer
    /// counts, and a sign-in that reports nothing keeps what was known.
    static func encryptionEnabled(signedIn: Bool?, known: Bool?) -> Bool? {
        if known == true || signedIn == true { return true }
        return signedIn ?? known
    }

    /// The account's OpenTodo user ID when it is known and not empty: what confirms who an
    /// account is.
    private static func confirmedUserID(_ account: SignedInAccount) -> String? {
        guard let id = account.userID, !id.isEmpty else { return nil }
        return id
    }

    /// What tells one account from another on this device: the same server and the same
    /// confirmed OpenTodo user ID. Without one on both sides nothing says the two are the
    /// same user, so they are not (security review S18).
    private static func isSameAccount(_ stored: SignedInAccount, _ other: SignedInAccount) -> Bool {
        guard stored.server == other.server, let id = confirmedUserID(stored) else { return false }
        return id == confirmedUserID(other)
    }

    /// Takes `accounts` off the list and puts them on record as signed out; their clients'
    /// auth goes at once.
    private static func signOut(_ accounts: [StoredAccount], in state: inout State) {
        for account in accounts {
            state.auths.removeValue(forKey: account.id)?.revoke()
            signOut(account, in: &state.list)
        }
        if state.list.current == nil { state.list.currentID = nil }
    }

    private static func signOut(_ account: StoredAccount, in list: inout AccountList) {
        list[account.id] = nil
        list.confirmedSignOuts.removeAll { $0 == account.id }
        guard !list.pendingSignOuts.contains(where: { $0.id == account.id }) else { return }
        list.pendingSignOuts.append(PendingSignOut(id: account.id, server: account.account.server))
    }

    /// Deletes the credentials and the data folder of each account on record.
    /// - Returns: those of which nothing is left.
    private func deleteData(of pending: [PendingSignOut]) -> [PendingSignOut] {
        state.withLock { state in
            for entry in pending { state.auths[entry.id] = nil }
        }
        expireContentKeys(of: pending.map(\.id))
        let deleted = pending.filter { entry in
            var deleted = true
            do {
                try credentials.removeAll(for: entry.id)
            } catch {
                deleted = false
            }
            if let folder = dataFolder(for: entry.id) {
                do {
                    try removeFolder(folder.url)
                } catch {
                    deleted = false
                }
            }
            return deleted
        }
        let ids = Set(deleted.map(\.id))
        state.withLock { state in
            for entry in pending {
                if ids.contains(entry.id) {
                    state.undeleted.remove(entry.id)
                } else {
                    state.undeleted.insert(entry.id)
                }
            }
        }
        return deleted
    }

    /// Ends every open encrypted session of `accounts` at once (issue #81): none of them
    /// stores, uses or removes a content key any more, even while its asynchronous close is
    /// still on the way (``ContentKeyLedger``). Ordinary sessions hold no such key.
    private func expireContentKeys(of accounts: [AccountID]) {
        for account in Set(accounts) { ContentKeyLedger.shared.retire(account, in: credentials) }
    }

    /// The servers whose Access login web data goes with `pending`: never a stored
    /// account's, nor `sparing` (the server of the account that is being stored).
    private func serversToDiscard(_ pending: [PendingSignOut], sparing: ServerAddress?) -> Set<ServerAddress> {
        var servers = Set(pending.compactMap(\.server))
        if let sparing { servers.remove(sparing) }
        for account in accounts { servers.remove(account.account.server) }
        return servers
    }

    private func clearPending(_ deleted: [PendingSignOut]) {
        guard !deleted.isEmpty else { return }
        let ids = Set(deleted.map(\.id))
        let changed = state.withLock { state -> Bool in
            let count = state.list.pendingSignOuts.count
            state.list.pendingSignOuts.removeAll { ids.contains($0.id) }
            return state.list.pendingSignOuts.count != count
        }
        if changed { persistSignOut() }
    }

    /// Tries the deletion of every account on record again, without waiting (launch, and
    /// before another account is stored). The web data is discarded in the background; the
    /// record is cleared after it.
    private func retryPendingSignOuts(sparing: ServerAddress?) {
        let pending = state.withLock { $0.list.pendingSignOuts }
        guard !pending.isEmpty else { return }
        let deleted = deleteData(of: pending)
        let servers = serversToDiscard(pending, sparing: sparing)
        guard let presenter, !servers.isEmpty else {
            clearPending(deleted)
            return
        }
        Task {
            for server in servers { await presenter.discardSession(for: server) }
            self.clearPending(deleted)
        }
    }

    private static func storedAccess(_ credential: AccessCredential, acceptedAt: Date) -> StoredCredential? {
        guard case let .loginToken(token) = credential else { return nil }
        return StoredCredential(
            value: token.revealedValue, expiresAt: AccessTokenClaims.expiry(of: token.revealedValue),
            acceptedAt: acceptedAt)
    }

    /// Sets `account`'s status and records why (``AccountStatusChange``).
    @discardableResult
    private func setStatus(
        _ status: AccountStatus, of account: AccountID, because reason: AccountStatusChange.Reason,
        error: AppError? = nil
    ) -> Bool {
        let now = environment.now()
        let changed = state.withLock { state -> Bool in
            guard var stored = state.list[account], stored.status != status else { return false }
            stored.status = status
            stored.statusChange = AccountStatusChange(reason, errorCode: error.map(Self.errorCode), at: now)
            state.list[account] = stored
            return true
        }
        if changed { persist() }
        return changed
    }

    /// The case name of an error that asks for a sign-in, as kept in ``AccountStatusChange``.
    static func errorCode(_ error: AppError) -> String {
        switch error {
        case .unauthorized: "unauthorized"
        case .expired: "expired"
        case .insufficientScope: "insufficientScope"
        case .accessGate: "accessGate"
        case .accessExpired: "accessExpired"
        default: "other"
        }
    }

    private func update(_ change: (inout AccountList) -> Void) throws(AccountStorageError) {
        state.withLock { change(&$0.list) }
        guard persist() else { throw .registry }
    }

    /// Writes the list. Never with an unavailable store: a list that could not be read
    /// must not be replaced by what this launch knows (security review S03).
    /// - Returns: whether it was written.
    @discardableResult
    private func persist() -> Bool {
        // Under the lock, so two writers can't store their lists in the wrong order.
        state.withLock { state in
            guard state.isAvailable else { return false }
            // One account or none is always written as older builds read it. The other
            // format is only ever set by an enrolment (``write(_:as:selecting:)``), so a
            // list an earlier build left with more accounts is never written as enrolled.
            if state.list.accounts.count <= 1 { state.list.format = .single }
            guard (try? registry.save(state.list)) != nil else { return false }
            state.signOutIsUnwritten = false
            return true
        }
    }

    /// ``persist()`` after an account came off the list or its record was cleared. When it can't
    /// be written, the stored list still names the account, and ``hasUnfinishedSignOut`` says so.
    @discardableResult
    private func persistSignOut() -> Bool {
        if persist() { return true }
        // An unreadable list never named an account of this launch.
        state.withLock { $0.signOutIsUnwritten = $0.isAvailable }
        return false
    }

    /// Makes `change` only if the changed list can be written.
    private func commit(_ change: (inout AccountList) -> Void) -> Bool {
        state.withLock { state in
            guard state.isAvailable else { return false }
            var list = state.list
            change(&list)
            if list.accounts.count <= 1 { list.format = .single }
            guard (try? registry.save(list)) != nil else { return false }
            state.list = list
            state.signOutIsUnwritten = false
            return true
        }
    }

    private func checkCurrentAccount() {
        guard let current = currentAccount, current.status == .active else { return }
        do {
            guard try credentials.credential(.openTodoToken, for: current.id) != nil else {
                setStatus(.tokenRejected, of: current.id, because: .tokenMissing)
                return
            }
            guard current.account.connectionMode == .accessLogin else { return }
            let access = try credentials.credential(.accessToken, for: current.id)
            if access == nil {
                setStatus(.accessExpired, of: current.id, because: .accessMissing)
            } else if access?.isExpired(at: environment.now()) == true {
                setStatus(.accessExpired, of: current.id, because: .accessExpired)
            }
        } catch {
            // Locked Keychain: nothing is known, so nothing is marked. The account's
            // clients read it again before their next request (``AccountAuth``).
            state.withLock { $0.lastCredentialError = error }
        }
    }

    /// Takes every account but the current one off a single-account list (issue #154) and
    /// puts the others on record as signed out; the launch then deletes their credentials
    /// and data folders, and the Access login web data of a server that the kept account
    /// doesn't use. A list without a valid current ID (this app never writes one for one
    /// account per device) keeps its first account, the one earlier builds showed.
    ///
    /// The accounts of a ``AccountListFormat/multiple`` list were enrolled (issue #53) and
    /// all stay; only a current ID that names none of them is cleared. With several
    /// accounts allowed, a single stored account without a current ID stays unselected
    /// too: that is what removing the current one of two leaves.
    private func discardLegacyAccounts() {
        let changed = state.withLock { state -> Bool in
            let list = state.list
            let hasCurrent = list.accounts.contains { $0.id == list.currentID }
            if list.format == .multiple || (allowsMultipleAccounts && list.accounts.count <= 1) {
                guard list.currentID != nil, !hasCurrent else { return false }
                state.list.currentID = nil
                return true
            }
            guard let kept = list.accounts.first(where: { $0.id == list.currentID }) ?? list.accounts.first else {
                return false
            }
            guard list.accounts.count > 1 || list.currentID != kept.id else { return false }
            Self.signOut(list.accounts.filter { $0.id != kept.id }, in: &state)
            state.list.currentID = kept.id
            return true
        }
        if changed { persist() }
    }

    private func removeOrphanedCredentials() {
        let known = Set(state.withLock { $0.list.accounts.map(\.id) })
        guard let stored = try? credentials.accountsWithCredentials() else { return }
        for orphan in stored.subtracting(known) { try? credentials.removeAll(for: orphan) }
    }

    /// Deletes the data folders of accounts that are not in the list: left behind when a
    /// sign-out's deletion failed or was cut short, or written again by a late Watch
    /// command or draft after it. Never the folder of a sign-in that could not be stored
    /// (``AccountDataFolder/unsavedSignIn``).
    private func removeOrphanedDataFolders() {
        guard let dataDirectory,
            let folders = try? FileManager.default.contentsOfDirectory(
                at: dataDirectory, includingPropertiesForKeys: [.isDirectoryKey])
        else { return }
        let known = Set(state.withLock { $0.list.accounts.map(\.id.rawValue) })
        for folder in folders where !known.contains(folder.lastPathComponent) {
            guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            // A sign-in that could not be stored (issue #387): kept for its user's next
            // sign-in, deleted at sign-out or when another account is stored.
            if FileManager.default.fileExists(atPath: AccountDataFolder(url: folder).unsavedSignIn.path) { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
