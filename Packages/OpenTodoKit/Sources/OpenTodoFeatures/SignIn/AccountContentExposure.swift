/// Whether what runs outside the app's windows may read and show the open account's
/// content (issue #81): the widgets, the Share extension, Spotlight, the Watch, Siri and App
/// Intents, and exports. ``AccountSession/contentExposure`` says which. Notifications show no
/// content either, but may still remind (``NotificationPrivacy``).
public enum AccountContentExposure: Hashable, Sendable {
    /// As before issue #81: everything outside the windows follows the account.
    case allowed
    /// Fail closed: the session may hold decrypted personal content in its database. Nothing
    /// outside the app's windows may read, index, show or export any of the account's
    /// content, whether or not the account turns out to be encrypted or is unlocked.
    case restricted

    /// An encrypted session may already have decrypted rows on disk while the
    /// database opens. Require a verified state before mounting the task views.
    public func showsAccountContent(at status: EncryptedSessionStatus?) -> Bool {
        if case let .transferPaused(reason) = status { return reason != .invalidResponse }
        return self == .allowed || status == .ordinary || status == .unlocked
    }
}

/// Where the open account's encrypted session stands (issue #81). See ``LiveAccounts``.
/// ``AccountSession/encryptedSessionStatus``
/// is `nil` otherwise.
public enum EncryptedSessionStatus: Hashable, Sendable {
    /// Why nothing of the account syncs until a new session opens it.
    public enum Block: Hashable, Sendable {
        /// The account was stored without its server user ID, so an encrypted profile
        /// cannot be tied to it. Signing in again records the ID.
        case unknownUser
        /// The server answered for another user than the account's.
        case wrongAccount
        /// The account's database records another server user than the account's.
        case identityConflict
        /// Encryption was turned off on the server (or its flag disappeared) after this
        /// session or this device knew the account as encrypted.
        case encryptionChanged
        /// Signed out or replaced: the session is over.
        case closed
    }

    /// No exchange has checked the server's profile yet. Nothing has been sent or pulled.
    case verifying
    /// The server says the account is not encrypted: it syncs as before.
    case ordinary
    /// The account is encrypted and this device holds no usable key for it: nothing is sent
    /// or pulled until the passphrase or the recovery key unlocks it.
    case locked
    /// The account's exchanges go through its encrypted transport.
    case unlocked
    /// Only a reason code reaches the UI. An unreadable reply covers cached content.
    public enum Pause: Hashable, Sendable {
        case unconfirmedScope, unsupportedWrite, invalidContent, invalidResponse, valueTooLarge
    }
    case transferPaused(Pause)
    /// Nothing syncs until the account is opened again.
    case blocked(Block)

    /// Whether the unlock screen can help.
    public var offersUnlock: Bool { self == .locked }
}
