import Observation
import OpenTodoModel

/// Decides whether the app shows the sign-in flow or its content, runs sign-out, and
/// asks the user to sign in again when a credential stopped working.
///
/// With no account it holds a fresh ``SignInModel``; when that finishes, the account
/// is kept and the content is shown. Sign-out asks first, and the question warns when
/// changes have not been sent yet (docs/architecture.md: "Sign-out wipes sensitive
/// local data after warning about unsent changes").
///
/// **Sign in again** (docs/design.md: "Sign in again", naming which of the two expired;
/// drafts and unsent changes are kept): ``markNeedsSignIn(_:)`` keeps the account and its
/// content and sets ``signInAgainReason``. ``signInAgain()`` then runs only the Cloudflare
/// Access login when the Access session ended (``onSignInAgain``), or a new sign-in flow
/// for the same server when the OpenTodo token was rejected (shown over the content while
/// ``signIn`` is set and ``account`` is not `nil`), or when the account's encryption has to be
/// confirmed again (``markEncryptionUnconfirmed(tokenWorks:)``, issue #81). When Access denies
/// the identity that logged in, ``signInWithAnotherAccount()`` runs the Access login again in
/// a fresh session (issue #123), instead of only hiding the error.
///
/// **Replacing an account** (issue #154): when the
/// token flow of "Sign in again" returns another OpenTodo user (``isAnotherAccount``), the
/// gate asks first, like sign-out, with the number of the signed-in account's unsent
/// changes (``accountSwitchRequest``). Confirming hands the result on (the app deletes the
/// old account, then stores the new one); cancelling changes nothing.
///
/// Storage is the app's job (``AccountSession`` in the live app): the gate only reports
/// through its callbacks.
@Observable
@MainActor
public final class SignInGateModel {
    /// Even restricted accounts with no extension queue have a distinct local ID.
    @ObservationIgnored var signOutOwner: (@MainActor () -> String?)?

    /// A pending sign-out question.
    public struct SignOutRequest: Hashable, Sendable {
        /// Changes not yet confirmed by the server; they are lost on sign-out. Saves of the
        /// account's extensions that the app has not taken in yet count too (``extensionSaves``).
        public var unsentChangeCount: Int
        /// `true` when the unsent changes could not be counted, because the account's
        /// database cannot be used and did not report them (issue #28), or the extensions'
        /// queue could not be read (audit 1). The question then warns that changes may be
        /// lost, without a number.
        public var unsentChangesAreUnknown: Bool
        /// What the account's extensions saved that is not in its database yet (audit 1),
        /// counted in ``unsentChangeCount``; `nil` without a shared folder to look in.
        /// Confirming checks it again (``SignInGateModel/signOut(confirming:)``).
        public private(set) var extensionSaves: PendingExtensionSaves?
        /// Local account that was selected when counting began, even without extension access.
        fileprivate var owner: String?
        /// The rest of the count, as asked: the repository's unsent changes and the edits.
        private var otherChangeCount: Int
        private var otherChangesAreUnknown: Bool

        public init(unsentChangeCount: Int, unsentChangesAreUnknown: Bool = false) {
            self.init(otherChanges: unsentChangeCount, otherChangesAreUnknown: unsentChangesAreUnknown, saves: nil)
        }

        init(otherChanges: Int, otherChangesAreUnknown: Bool, saves: PendingExtensionSaves?) {
            otherChangeCount = max(0, otherChanges)
            self.otherChangesAreUnknown = otherChangesAreUnknown
            extensionSaves = saves
            unsentChangeCount = otherChangeCount + (saves?.count ?? 0)
            unsentChangesAreUnknown = otherChangesAreUnknown || saves?.isUnknown == true
        }

        /// The same question with what the extensions have waiting `now`; the rest as asked.
        func replacingSaves(with now: PendingExtensionSaves) -> SignOutRequest {
            var now = now
            // Taken in before this question counted the outbox: in that count, not twice.
            if let counted = extensionSaves?.takenInBefore {
                now.takenInSince.subtract(counted)
                now.takenInBefore = counted
            }
            var updated = SignOutRequest(
                otherChanges: otherChangeCount, otherChangesAreUnknown: otherChangesAreUnknown, saves: now)
            updated.owner = owner
            return updated
        }

        /// Whether this question warned about as much as `now` would lose. One that said the
        /// changes are unknown warned about whatever is there; a known count does not cover
        /// changes that can no longer be counted.
        func covers(_ now: SignOutRequest) -> Bool {
            if unsentChangesAreUnknown { return true }
            return !now.unsentChangesAreUnknown && now.unsentChangeCount <= unsentChangeCount
        }

        /// Whether the question must warn that unsent changes will be lost.
        public var warnsAboutUnsentChanges: Bool { unsentChangeCount > 0 || unsentChangesAreUnknown }
    }

    /// A pending question before another account replaces the signed-in one (issue #154).
    public struct AccountSwitchRequest: Hashable, Sendable {
        /// The account the token flow signed in to.
        public var newAccount: SignedInAccount
        /// The signed-in account's changes not yet on the server; they are deleted with its
        /// local data.
        public var unsentChangeCount: Int
        /// `true` when nothing says the sign-in is another OpenTodo user, only that it could
        /// not be confirmed as the same one: the server is the same, but the signed-in
        /// account or the new sign-in has no user ID (security review S18). The question
        /// then says so instead of "another account".
        public var identityIsUnconfirmed: Bool

        /// An unreadable database may still contain edits that switching will erase.
        public var unsentChangesAreUnknown: Bool
        /// The question's count as the sign-out question has it, with the extensions'
        /// saves (audit 1); checked again when the user confirms.
        private(set) var question: SignOutRequest

        public init(
            newAccount: SignedInAccount, unsentChangeCount: Int, identityIsUnconfirmed: Bool = false,
            unsentChangesAreUnknown: Bool = false
        ) {
            self.init(
                newAccount: newAccount, identityIsUnconfirmed: identityIsUnconfirmed,
                question: SignOutRequest(
                    unsentChangeCount: unsentChangeCount, unsentChangesAreUnknown: unsentChangesAreUnknown))
        }

        init(newAccount: SignedInAccount, identityIsUnconfirmed: Bool, question: SignOutRequest) {
            self.newAccount = newAccount
            self.identityIsUnconfirmed = identityIsUnconfirmed
            self.question = question
            unsentChangeCount = question.unsentChangeCount
            unsentChangesAreUnknown = question.unsentChangesAreUnknown
        }

        /// What the account's extensions saved that is not in its database yet, counted in
        /// ``unsentChangeCount``.
        public var extensionSaves: PendingExtensionSaves? { question.extensionSaves }

        /// Whether the question must warn that unsent changes will be lost.
        public var warnsAboutUnsentChanges: Bool { unsentChangeCount > 0 || unsentChangesAreUnknown }
    }

    /// The signed-in account; `nil` shows the sign-in flow.
    public private(set) var account: SignedInAccount? {
        didSet { accountChanges += 1 }
    }
    /// How often ``account`` was set. A confirmation that counts again notices by it that the
    /// account was signed out or switched meanwhile, also when the same one is back.
    @ObservationIgnored private var accountChanges = 0
    /// The running sign-in flow: the first sign-in while there is no account, or a new
    /// sign-in for the same account after its token was rejected or its encryption has to be
    /// confirmed again.
    public private(set) var signIn: SignInModel?
    /// Set while the sign-out question is shown.
    public private(set) var signOutRequest: SignOutRequest?
    /// Set while the question before switching to another account is shown (issue #154).
    public private(set) var accountSwitchRequest: AccountSwitchRequest?
    /// Why the account has to sign in again; `nil` while it works. Only what the app says and
    /// which login it runs: the stored ``AccountStatus`` is the session's and does not follow it.
    public private(set) var signInAgainReason: SignInAgainReason?
    /// Set while the Access login for "Sign in again" runs.
    public private(set) var isSigningInAgain = false
    /// The last failure of "Sign in again" that is not itself a reason to sign in again
    /// (offline, tunnel down, access denied, …).
    public private(set) var signInAgainError: AppError?

    /// Called after a finished sign-in (first sign-in, or a new token for the account).
    public var onSignedIn: (@MainActor (SignInResult) -> Void)?
    /// Called when the server told the sign-in flow that its account is encrypted
    /// (``SignInModel/onEncryptionReport``), before the flow is finished.
    var onEncryptionReport: (@MainActor (SignInResult) -> Void)?
    /// Called after a confirmed sign-out. The app wipes the Keychain items, the Access
    /// web view's data store and the local data here.
    public var onSignedOut: (@MainActor (SignedInAccount) -> Void)?
    /// Runs the Cloudflare Access login again for the current account; with `freshSession`,
    /// the login web view's data for the server is discarded first, so another identity
    /// can log in. Returns `false` when the user closed the login; throws the classified
    /// failure.
    public var onSignInAgain: (@MainActor (_ freshSession: Bool) async throws(AppError) -> Bool)?
    /// Whether a finished sign-in belongs to another account than the signed-in one
    /// (``AccountManager/isAnotherAccount(_:)`` in the live app). Without it, every new
    /// token is for the signed-in account (fixture data).
    public var isAnotherAccount: (@MainActor (SignInResult) -> Bool)?

    /// A renewal must never retire this account's extension saves or data to
    /// discover only afterwards that another stored account owns the server.
    @ObservationIgnored var canReplaceAccount: (@MainActor (SignInResult) -> Bool)?
    public private(set) var replacementRefused = false

    public func dismissReplacementRefusal() { replacementRefused = false }

    private func acceptsReplacement(_ result: SignInResult) -> Bool {
        guard canReplaceAccount?(result) == false else { return true }
        cancelSignInAgain()
        replacementRefused = true
        return false
    }

    /// Whether a sign-in that ``isAnotherAccount`` reports is one whose identity could not
    /// be confirmed, not a known other user (``AccountManager/hasUnconfirmedIdentity(_:)``
    /// in the live app); `false` without it.
    public var hasUnconfirmedIdentity: (@MainActor (SignInResult) -> Bool)?
    /// A problem with what the device keeps of the account, for the status banner
    /// (``AccountSession`` sets it in the live app); `nil` shows none.
    public var storageNotice: StorageNotice?
    /// What the device keeps of the sign-in, for Settings › Copy Diagnostics
    /// (``AccountSession/signInDiagnostics`` in the live app); `nil` without it.
    @ObservationIgnored public var signInDiagnostics: (@MainActor () -> SettingsDiagnostics.SignIn)?
    /// "Retry" of ``storageNotice`` (``AccountSession/retryStorage()`` in the live app).
    public var onRetryStorage: (@MainActor () async -> Void)?
    /// Whether ``retryStorage()`` is running.
    public private(set) var isRetryingStorage = false
    /// Why the signed-in account's database cannot be used, while it cannot (issue #28;
    /// ``AccountSession`` sets it in the live app). The app shows it instead of the
    /// account's content, so a database that did not open never looks like an empty
    /// account; `nil` shows the content.
    public var databaseUnavailable: DatabaseUnavailable?
    /// `true` while the signed-in account's database is being opened or migrated
    /// (``AccountSession`` sets it in the live app). The app shows that instead of the
    /// account's content, which is not there yet; never an empty account.
    public var isOpeningDatabase = false
    /// "Retry" of ``databaseUnavailable`` (``AccountSession/retryDatabase()`` in the live app).
    public var onRetryDatabase: (@MainActor () async -> Void)?
    /// Whether ``retryDatabase()`` is running.
    public private(set) var isRetryingDatabase = false

    /// Counts the signed-in account's unsent changes for the account-switch question
    /// (``UnsentChanges`` in the live app); 0 without it. `nil` from it means they could
    /// not be counted (audit B-7).
    public var unsentChangeCount: (@MainActor () async -> Int?)?
    /// Counts the text the task details could not save yet (``TaskEditDraftStore`` in the
    /// live app); 0 without it. It is deleted with the account's data like the unsent
    /// changes, so both questions count it with them (audit B-6). `nil` from it means the
    /// drafts could not be read.
    public var unsavedEditCount: (@MainActor () -> Int?)?
    /// The signed-in account's saves in the folder shared with the extensions (audit 1;
    /// ``AccountSession`` in the live app, also while the account's database is not open):
    /// what the Share extension and the widgets saved and the app has not taken in. Both
    /// questions count it, and confirming retires the account there only when nothing came
    /// that the question did not count. `nil` from it, or without it, there is no such folder
    /// (fixture data, tests).
    @ObservationIgnored public var extensionSaves: (@MainActor () -> ExtensionSaves?)?

    /// The other account's sign-in, held while ``accountSwitchRequest`` asks.
    @ObservationIgnored private var pendingSwitch: SignInResult?

    private let makeSignIn: @MainActor () -> SignInModel
    private let makeSignInAgain: (@MainActor (SignedInAccount) -> SignInModel)?

    /// - Parameters:
    ///   - account: The stored account, or `nil` to start with the sign-in flow.
    ///   - signInAgainReason: The stored account's status, when it must sign in again.
    ///   - makeSignIn: Creates a fresh flow (first launch and after every sign-out).
    ///   - makeSignInAgain: Creates the flow for a new token of `account` (pre-filled with
    ///     its server). Defaults to `makeSignIn`.
    public init(
        account: SignedInAccount?,
        signInAgainReason: AccountStatus? = nil,
        makeSignIn: @escaping @MainActor () -> SignInModel,
        makeSignInAgain: (@MainActor (SignedInAccount) -> SignInModel)? = nil
    ) {
        self.account = account
        self.makeSignIn = makeSignIn
        self.makeSignInAgain = makeSignInAgain
        if account == nil {
            startSignIn()
        } else {
            self.signInAgainReason = signInAgainReason?.signInAgainReason
        }
    }

    /// Whether the sign-in flow runs over the content to renew the account's token.
    public var isRenewingSignIn: Bool { account != nil && signIn != nil }

    // MARK: Storage

    /// The user picked "Retry" on the storage notice. Does nothing for a notice that
    /// trying again cannot change, or while a try runs.
    public func retryStorage() async {
        guard storageNotice?.canRetry == true, !isRetryingStorage, let onRetryStorage else { return }
        isRetryingStorage = true
        defer { isRetryingStorage = false }
        await onRetryStorage()
    }

    /// The user picked "Retry" on the database notice. Does nothing without a notice, or
    /// while a try runs.
    public func retryDatabase() async {
        guard databaseUnavailable != nil, !isRetryingDatabase, let onRetryDatabase else { return }
        isRetryingDatabase = true
        defer { isRetryingDatabase = false }
        await onRetryDatabase()
    }

    /// The stored account turned up after all (the account list could be read on a second
    /// try): the sign-in flow closes and the account shows, with "Sign in again" when
    /// `signInAgainReason` says so. Does nothing while an account is signed in.
    public func restore(_ account: SignedInAccount, signInAgainReason reason: AccountStatus? = nil) {
        guard self.account == nil else { return }
        pendingSwitch = nil
        accountSwitchRequest = nil
        signIn = nil
        self.account = account
        replacementRefused = false
        signInAgainError = nil
        signInAgainReason = reason?.signInAgainReason
    }

    /// The stored account turned up while a first sign-in was finishing, and that sign-in
    /// is not for it (``AccountSession``, issue #387): the stored account shows, as
    /// ``restore(_:signInAgainReason:)`` would have shown it, instead of the one that just
    /// signed in.
    public func show(_ account: SignedInAccount, signInAgainReason reason: AccountStatus? = nil) {
        self.account = nil
        restore(account, signInAgainReason: reason)
    }

    /// The account's credential works again without the user (a stored "token rejected"
    /// that the server no longer confirms, issue #387): "Sign in again" goes, and so does
    /// the flow that was renewing the token.
    public func signedInAgain() {
        guard account != nil else { return }
        pendingSwitch = nil
        accountSwitchRequest = nil
        signIn = nil
        signInAgainReason = nil
        signInAgainError = nil
    }

    // MARK: Sign out

    /// Asks before signing out. `unsentChangeCount` comes from the local store; `nil` when
    /// it could not be read. The extensions' saves are counted against what was taken in
    /// now; ``requestSignOut(counting:)`` counts them against the moment before the store.
    public func requestSignOut(unsentChangeCount: Int?) {
        guard account != nil else { return }
        signOutRequest = signOutQuestion(unsentChangeCount: unsentChangeCount)
    }

    /// Asks before signing out, with the store's unsent changes counted fresh by `count`
    /// (`nil`: unreadable), and what the extensions saved that the app has not taken in yet:
    /// a save taken in while the store is counted is counted once (audit 1).
    public func requestSignOut(counting count: @MainActor () async -> Int?) async {
        guard let account else { return }
        let question = await signOutQuestion(counting: count)
        // Signed out or replaced meanwhile: there is nothing to ask about any more.
        guard self.account == account, question.owner == signOutOwner?(),
            extensionSaves?()?.accountID == question.extensionSaves?.accountID
        else {
            return
        }
        signOutRequest = question
    }

    /// The sign-out question with the store's unsent changes counted by `count` (`nil`:
    /// unreadable). What the intake had taken in is noted before `count` runs, so a save it
    /// takes in meanwhile is counted here, and confirming notices any taken in after that.
    public func signOutQuestion(counting count: @MainActor () async -> Int?) async -> SignOutRequest {
        let saves = extensionSaves?()
        let owner = signOutOwner?()
        var baseline = saves?.takenIn() ?? []
        // A handoff can finish on either side of the database read. Count again against
        // its receipt rather than counting both the outbox entry and the handoff.
        let unsent = await count()
        let pending = saves?.pending(since: baseline)
        guard let pending, !pending.takenInSince.isEmpty else {
            return signOutQuestion(unsentChangeCount: unsent, saves: pending, owner: owner)
        }
        baseline.formUnion(pending.takenInSince)
        let updated = await count()
        let latest = saves?.pending(since: baseline)
        // Don't keep the dialog waiting under sustained traffic. Warn without a number.
        return signOutQuestion(
            unsentChangeCount: latest?.takenInSince.isEmpty == true ? updated : nil, saves: latest, owner: owner)
    }

    /// The sign-out question for `unsentChangeCount`, counted in the open repository, and
    /// the text the task details could not save (``unsavedEditCount``, audit B-6). A count
    /// that could not be read (`nil`, audit B-7) makes the changes unknown, never 0. While
    /// the account's database cannot be used (``databaseUnavailable``, issue #28) no
    /// repository is open and that count says nothing: the question then carries what the
    /// database itself reported, or says that the unsent changes are unknown, so a sign-out
    /// never promises that nothing is lost when nobody could look. The same holds while the
    /// database is still being opened (``isOpeningDatabase``).
    ///
    /// The extensions' saves that the app has not taken in yet are counted too (audit 1;
    /// ``extensionSaves``), each once: a save taken in is the repository's.
    public func signOutQuestion(unsentChangeCount: Int?) -> SignOutRequest {
        let saves = extensionSaves?()
        return signOutQuestion(
            unsentChangeCount: unsentChangeCount, saves: saves.map { $0.pending(since: $0.takenIn()) },
            owner: signOutOwner?())
    }

    private func signOutQuestion(
        unsentChangeCount: Int?, saves: PendingExtensionSaves?, owner: String?
    ) -> SignOutRequest {
        let unsent: Int? =
            if let databaseUnavailable {
                databaseUnavailable.unsentChangeCount
            } else if isOpeningDatabase {
                nil
            } else {
                unsentChangeCount
            }
        let edits: Int? = if let unsavedEditCount { unsavedEditCount() } else { 0 }
        var question = SignOutRequest(
            otherChanges: (unsent ?? 0) + (edits ?? 0), otherChangesAreUnknown: unsent == nil || edits == nil,
            saves: saves)
        question.owner = owner
        return question
    }

    /// The user kept the account.
    public func cancelSignOut() {
        signOutRequest = nil
    }

    /// The question `presented` was dismissed: it closes, unless another question replaced
    /// it meanwhile (confirming asked again, ``confirmSignOut(_:)``).
    public func cancelSignOut(_ presented: SignOutRequest?) {
        guard signOutRequest == presented else { return }
        signOutRequest = nil
    }

    /// The user confirmed `question` in the app: signs out, or shows the question again when
    /// more would be lost now than it said (``recountAndSignOut(confirming:)``).
    public func recountAndConfirmSignOut(_ question: SignOutRequest) async {
        if let again = await recountAndSignOut(confirming: question) {
            signOutRequest = again
        } else {
            // Signed out, or `question` was about an account that is no longer open. A question
            // asked for the next one stays.
            cancelSignOut(question)
        }
    }

    /// The user confirmed `question`, shown here or by the Mac's Settings window. Counts the
    /// account's unsent changes and task edits again before ``signOut(confirming:)``, because
    /// another window can add some while the question shows.
    ///
    /// Asks again only when the total grew or can no longer be read; fewer changes, or an edit
    /// that was saved into the outbox, need no second answer. Nothing is signed out when the
    /// account was signed out or switched during the count.
    /// - Returns: the question to ask instead; `nil` once signed out, or when `question` is not
    ///   about the open account.
    public func recountAndSignOut(confirming question: SignOutRequest) async -> SignOutRequest? {
        guard account != nil, isAboutOpenAccount(question) else { return nil }
        let changes = accountChanges
        let now = await recount(question)
        guard changes == accountChanges else { return nil }
        // No suspension from here on: nothing typed in the app comes between count and sign-out.
        return signOut(confirming: question, recount: now)
    }

    /// `question` as it would be asked now. `nil` when there is nothing to compare: it said
    /// that the changes are unknown (a database that does not open must not hold up signing
    /// out), or no store counts them (fixture data).
    private func recount(_ question: SignOutRequest) async -> SignOutRequest? {
        guard !question.unsentChangesAreUnknown, let unsentChangeCount else { return nil }
        return await signOutQuestion(counting: unsentChangeCount)
    }

    /// Whether `question` counted the account that is open now: a Settings window can outlive
    /// the account whose changes it counted.
    private func isAboutOpenAccount(_ question: SignOutRequest) -> Bool {
        question.owner == signOutOwner?() && question.extensionSaves?.accountID == extensionSaves?()?.accountID
    }

    /// What to ask instead of going on with `question`; `nil` once the account is retired in the
    /// shared folder, when there is one. `recount` is the question as of now, if it was counted.
    private func questionToAskAgain(after question: SignOutRequest, recount: SignOutRequest?) -> SignOutRequest? {
        if let recount, !question.covers(recount) { return recount }
        guard let saves = extensionSaves?(), case let .askAgain(now) = saves.confirm(question.extensionSaves) else {
            return nil
        }
        return (recount ?? question).replacingSaves(with: now)
    }

    /// The user confirmed the question shown: see ``confirmSignOut(_:)``.
    public func confirmSignOut() {
        guard let signOutRequest else { return }
        confirmSignOut(signOutRequest)
    }

    /// The user confirmed `question`: signs out (``signOut(confirming:)``), or shows the
    /// question again when the extensions saved more than it said. The app's button uses
    /// ``recountAndConfirmSignOut(_:)``.
    public func confirmSignOut(_ question: SignOutRequest) {
        signOutRequest = signOut(confirming: question)
    }

    /// The user confirmed `question`: forget the account and start a new sign-in flow. This
    /// step cannot wait, so it does not read the outbox again; what the user confirms goes
    /// through ``recountAndSignOut(confirming:)``.
    ///
    /// First the account's saves in the shared folder are looked at again, under the
    /// folder's lock (audit 1): when something was saved or taken in that `question` did not
    /// count, or the folder can no longer be read, nothing is signed out and the question to
    /// ask instead is returned. Otherwise the account is retired there in the same step, so no
    /// extension can save for it any more; what it had waiting is discarded, as the question said.
    /// - Returns: `nil` once signed out, or when no account is signed in.
    @discardableResult
    public func signOut(confirming question: SignOutRequest) -> SignOutRequest? {
        signOut(confirming: question, recount: nil)
    }

    private func signOut(confirming question: SignOutRequest, recount: SignOutRequest?) -> SignOutRequest? {
        guard let account, isAboutOpenAccount(question) else { return nil }
        if let again = questionToAskAgain(after: question, recount: recount) { return again }
        signOutRequest = nil
        pendingSwitch = nil
        accountSwitchRequest = nil
        self.account = nil
        signInAgainReason = nil
        signInAgainError = nil
        onSignedOut?(account)
        startSignIn()
        return nil
    }

    // MARK: Sign in again

    /// A credential of the account stopped working (reported by sync). The content and
    /// every unsent change stay; the app shows "Sign in again".
    public func markNeedsSignIn(_ status: AccountStatus) {
        guard account != nil, let reason = status.signInAgainReason else { return }
        // A rejected token outranks an ended Access session: the token needs the user too. So
        // does an unconfirmed encryption, which the Access login alone does not confirm.
        if reason == .accessExpired, let current = signInAgainReason, current != .accessExpired { return }
        signInAgainReason = reason
        signInAgainError = nil
    }

    /// The account's entry lost that the account is encrypted (issue #81,
    /// ``AccountManager/hasLostEncryption(_:)``): the app shows "Sign in again" and says that the
    /// encryption has to be confirmed again, not that a credential stopped working.
    ///
    /// Changes only what is shown and that the complete sign-in runs, also when the Access
    /// session ended. A token known to be rejected keeps its own words: it needs a new one, and
    /// that sign-in confirms the encryption too.
    /// - Parameter tokenWorks: the server has just accepted the token that was stored as rejected.
    public func markEncryptionUnconfirmed(tokenWorks: Bool = false) {
        guard account != nil, signInAgainReason != .encryptionUnconfirmed else { return }
        if signInAgainReason == .tokenRejected, !tokenWorks { return }
        signInAgainReason = .encryptionUnconfirmed
        signInAgainError = nil
    }

    /// Carries out "Sign in again" for the current ``signInAgainReason``.
    public func signInAgain() async {
        await signInAgain(freshSession: false)
    }

    /// "Sign in with another account" after Access denied the identity of the last
    /// re-login (``signInAgainError`` is `accessDenied`): the Access login again, in a fresh
    /// session of the app's own login web view.
    public func signInWithAnotherAccount() async {
        await signInAgain(freshSession: true)
    }

    /// Carries out what the user picked on the banner of ``signInAgainError``: Retry and
    /// Sign in run the login again, "Sign in with another account" runs it in a fresh
    /// session; anything else hides the error (the banner of ``signInAgainReason`` stays).
    public func recoverSignInAgain(_ recovery: SignInModel.Recovery) async {
        switch recovery {
        case .retry, .signIn:
            await signInAgain(freshSession: false)
        case .signInWithAnotherAccount:
            await signInAgain(freshSession: true)
        case .useServiceToken, .pasteTokenAgain:
            dismissSignInAgainError()
        }
    }

    private func signInAgain(freshSession: Bool) async {
        guard let account, !isSigningInAgain, let reason = signInAgainReason else { return }
        switch reason {
        case .tokenRejected, .encryptionUnconfirmed:
            startSignInAgain(for: account)
        case .accessExpired:
            guard let onSignInAgain else {
                startSignInAgain(for: account)
                return
            }
            isSigningInAgain = true
            signInAgainError = nil
            defer { isSigningInAgain = false }
            do {
                // Found while the login was open: the Access login does not confirm it.
                if try await onSignInAgain(freshSession), signInAgainReason != .encryptionUnconfirmed {
                    signInAgainReason = nil
                }
            } catch {
                if AccountStatus(signInError: error) == .tokenRejected {
                    signInAgainReason = .tokenRejected
                    startSignInAgain(for: account)
                } else {
                    signInAgainError = error
                }
            }
        }
    }

    // MARK: Sign in from a screen

    /// The actions a screen offers that shows `error` instead of its content (a list
    /// without a local copy, `ListPhase.unavailable`; issue #126), most important first:
    /// the design system's actions for the error (``SignInModel/recoveries(for:)``) that
    /// can be carried out there.
    ///
    /// - Retry is the screen's own: it retries the sync.
    /// - Sign in, "Paste token again" and "Sign in with another account" are this gate's
    ///   (``recover(_:from:)``), so they need a signed-in account (`signedIn`), like the
    ///   "Sign in again" banner.
    /// - "Use service token" is left out: the gate renews the credential the account
    ///   already uses; a service token is chosen in the first sign-in.
    public static func screenRecoveries(for error: AppError, signedIn: Bool) -> [SignInModel.Recovery] {
        SignInModel.recoveries(for: error).filter { recovery in
            switch recovery {
            case .retry: true
            case .signIn, .pasteTokenAgain, .signInWithAnotherAccount: signedIn
            case .useServiceToken: false
            }
        }
    }

    /// ``screenRecoveries(for:signedIn:)`` for this gate's account.
    public func screenRecoveries(for error: AppError) -> [SignInModel.Recovery] {
        Self.screenRecoveries(for: error, signedIn: account != nil)
    }

    /// Carries out a sign-in action picked on a screen that shows `error`, through "Sign in
    /// again" like the gate's banner: the account is marked for the credential `error`
    /// names (``markNeedsSignIn(_:)``), then the Access login or the token flow runs.
    /// "Sign in with another account" (Access denied the identity that logged in) runs the
    /// Access login in a fresh session; Access denial marks the Access session as ended,
    /// because it can't be used any more. Retry and "Use service token" do nothing here.
    public func recover(_ recovery: SignInModel.Recovery, from error: AppError) async {
        guard account != nil else { return }
        switch recovery {
        case .retry, .useServiceToken:
            return
        case .signIn, .pasteTokenAgain:
            if let status = AccountStatus(signInError: error) { markNeedsSignIn(status) }
            await signInAgain(freshSession: false)
        case .signInWithAnotherAccount:
            markNeedsSignIn(AccountStatus(signInError: error) ?? .accessExpired)
            await signInAgain(freshSession: true)
        }
    }

    /// Closes the sign-in flow that renews the token; the account stays marked.
    public func cancelSignInAgain() {
        guard isRenewingSignIn else { return }
        pendingSwitch = nil
        accountSwitchRequest = nil
        signIn = nil
    }

    // MARK: Another account

    /// The user confirmed `request` in the app: ``confirmAccountSwitch()``, once the signed-in
    /// account's unsent changes and task edits are counted again. The question shows again when
    /// they grew or can no longer be read (``recountAndSignOut(confirming:)``).
    ///
    /// The question goes at once and the sign-in stays held while counting, so the dialog that
    /// closes after its button does not cancel the switch (``cancelAccountSwitch(_:)``).
    public func recountAndConfirmAccountSwitch(_ request: AccountSwitchRequest) {
        guard accountSwitchRequest == request, let result = pendingSwitch else { return }
        accountSwitchRequest = nil
        let changes = accountChanges
        Task { [weak self] in
            let now = await self?.recount(request.question)
            guard let self, self.pendingSwitch == result else { return }
            guard changes == self.accountChanges else {
                self.cancelAccountSwitch()
                return
            }
            self.switchAccount(to: result, confirming: request, recount: now)
        }
    }

    /// The user confirmed the switch: the other account's sign-in goes on to the app, which
    /// deletes the signed-in account (credentials and local data) before storing the new one.
    ///
    /// Like ``signOut(confirming:)``, the signed-in account's saves in the shared folder are
    /// looked at again first (audit 1): when more would be lost now than the question said,
    /// it shows again with the new count instead, and nothing is switched. Otherwise the
    /// account is retired there, so nothing of it ever reaches the new account.
    ///
    /// The signed-in account may have learned its user ID while the question was open, and
    /// the sign-in turn out to be its own. It then goes on as a new token of the account,
    /// which keeps everything and is not retired: an ID that is retired once can never be
    /// used by the extensions again.
    ///
    /// The app's button uses ``recountAndConfirmAccountSwitch(_:)``: this step cannot wait, so it
    /// does not read the outbox again.
    public func confirmAccountSwitch() {
        guard let request = accountSwitchRequest, let result = pendingSwitch else { return }
        switchAccount(to: result, confirming: request, recount: nil)
    }

    private func switchAccount(
        to result: SignInResult, confirming request: AccountSwitchRequest, recount: SignOutRequest?
    ) {
        if request.question.owner == signOutOwner?(), isAnotherAccount?(result) == false {
            accountSwitchRequest = nil
            pendingSwitch = nil
            finish(result)
            return
        }
        guard acceptsReplacement(result) else { return }
        guard isAboutOpenAccount(request.question) else {
            cancelAccountSwitch()
            return
        }
        if let again = questionToAskAgain(after: request.question, recount: recount) {
            accountSwitchRequest = AccountSwitchRequest(
                newAccount: request.newAccount, identityIsUnconfirmed: request.identityIsUnconfirmed, question: again)
            return
        }
        accountSwitchRequest = nil
        pendingSwitch = nil
        finish(result)
    }

    /// The user kept the signed-in account: the other account's sign-in is dropped and the
    /// sign-in flow closes. Nothing else changes; "Sign in again" stays.
    public func cancelAccountSwitch() {
        guard pendingSwitch != nil else { return }
        accountSwitchRequest = nil
        pendingSwitch = nil
        signIn = nil
    }

    /// The question `presented` was dismissed: ``cancelAccountSwitch()``, unless confirming
    /// took it away to count again, or replaced it with a new question, meanwhile.
    public func cancelAccountSwitch(_ presented: AccountSwitchRequest?) {
        guard let presented, accountSwitchRequest == presented else { return }
        cancelAccountSwitch()
    }

    /// Hides the last "Sign in again" failure.
    public func dismissSignInAgainError() {
        signInAgainError = nil
    }

    // MARK: Flow

    private func startSignIn() {
        attach(makeSignIn())
    }

    private func startSignInAgain(for account: SignedInAccount) {
        attach(makeSignInAgain?(account) ?? makeSignIn())
    }

    private func attach(_ model: SignInModel) {
        model.onFinish = { [weak self, weak model] result in
            guard let self, let model, self.signIn === model else { return }
            self.complete(result)
        }
        model.onEncryptionReport = { [weak self] in self?.onEncryptionReport?($0) }
        signIn = model
    }

    private func complete(_ result: SignInResult) {
        if account != nil, isAnotherAccount?(result) == true {
            guard acceptsReplacement(result) else { return }
            askBeforeSwitching(to: result)
        } else {
            finish(result)
        }
    }

    /// Holds the other account's sign-in and asks once the unsent changes are counted. The
    /// sign-in flow stays open behind the question.
    private func askBeforeSwitching(to result: SignInResult) {
        pendingSwitch = result
        accountSwitchRequest = nil
        let count = unsentChangeCount
        let isUnconfirmed = hasUnconfirmedIdentity?(result) ?? false
        Task { [weak self] in
            guard let self, self.pendingSwitch == result else { return }
            let question = await self.signOutQuestion(counting: {
                if let count { return await count() }
                return 0
            })
            guard self.pendingSwitch == result, self.acceptsReplacement(result) else { return }
            self.accountSwitchRequest = AccountSwitchRequest(
                newAccount: result.account, identityIsUnconfirmed: isUnconfirmed, question: question)
        }
    }

    private func finish(_ result: SignInResult) {
        account = result.account
        signIn = nil
        signInAgainReason = nil
        signInAgainError = nil
        onSignedIn?(result)
    }
}
