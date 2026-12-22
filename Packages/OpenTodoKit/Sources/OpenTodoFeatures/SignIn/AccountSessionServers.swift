import OpenTodoCredentials

/// Why ``AccountSession/switchServer(to:)`` or ``AccountSession/addServer(_:)`` changed
/// nothing (issue #54). Never carries a secret.
public enum ServerChangeError: Error, Hashable, Sendable {
    /// Several accounts are not enabled for this session, or this device cannot keep them:
    /// the account list is unreadable, or the open account's own sign-in could not be stored.
    case unavailable
    /// Another change, a sign-out or an Access login runs, or the open account changed
    /// meanwhile. Worth another try.
    case busy
    /// No account with that ID is stored.
    case unknownServer
    /// The open account has text that would be lost with it: a draft that could not be
    /// written, or one an encrypted account keeps in memory only. The user saves or discards
    /// it first.
    case unsavedEdits
    /// The open account's widgets or Share extension saved something the app has not taken
    /// in yet, or that cannot be told.
    case extensionSavesWaiting
    /// The server did not say which user signed in, or nothing confirms that it is not the
    /// account already stored for that server.
    case unconfirmedIdentity
    /// Another user's account of the same server is stored under this ID; sign out of it first.
    case serverInUse(AccountID)
    /// The Keychain or the account list refused the change, and it was taken back.
    case notStored(AccountStorageError)

    init(_ error: AccountChangeError) {
        self =
            switch error {
            case .multipleAccountsDisabled, .storeUnavailable: .unavailable
            case .unknownAccount: .unknownServer
            case .unconfirmedIdentity, .differentAccount: .unconfirmedIdentity
            case let .serverInUse(id), let .alreadyEnrolled(id): .serverInUse(id)
            case let .notStored(problem): .notStored(problem)
            }
    }
}
