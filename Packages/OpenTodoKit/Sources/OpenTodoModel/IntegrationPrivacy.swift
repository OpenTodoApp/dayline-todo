import Foundation

/// What the Apple integrations may do with one account's content (issue #81): the widgets
/// and the Share extension, the Watch and its complications, Siri and the Shortcuts app, and
/// Spotlight. Each of them keeps or sends a copy outside the app's process, so for an
/// encrypted account they follow this policy, not the account's data. Local notifications and
/// the app icon's count have their own (`NotificationPrivacy`).
///
/// The account session decides; the integrations only read it. A value names the account
/// it was determined for (``accountID``), so a policy that is late for an account switch
/// never applies to the next account: a bridge asks for ``disclosure(for:)`` and
/// ``allowsWrites(for:)`` with the account it serves, and a mismatch withholds everything.
///
/// - **No encryption** (``Encryption/off``): the 1.0 behavior. ``legacy`` is that policy
///   for whichever account is open, the default until the session connects one, so Release
///   builds and accounts without encryption are unchanged.
/// - **Reported** (``Encryption/reported``): an ordinary account whose server says that it is
///   encrypted now, until the new sign-in settles it. Nothing about the content leaves the app and
///   a previous copy is withdrawn, as for an unknown one. The account itself goes on as an ordinary
///   one, so what is written for it is still taken in and nothing that waits is lost.
/// - **Unknown or locked:** nothing about the content leaves the app and integrations write
///   nothing. A previous copy is to be withdrawn by the bridge.
/// - **Unlocked:** writes are accepted. Decrypted content still stays in the app unless
///   ``allowsDecryptedExport`` was granted explicitly; until then notifications are
///   redacted (no titles, project or place names) and lists, indexes and entity pickers
///   show nothing.
public struct IntegrationPrivacy: Hashable, Sendable {
    /// What the session knows about the account's end-to-end encryption.
    public enum Encryption: Hashable, Sendable {
        /// The account does not use OpenTodo encryption.
        case off
        /// Opened as an account without encryption, but its server has said since that it is
        /// encrypted (`StoredAccount.encryptionReported`).
        case reported
        /// Not known yet: the profile was not read, or the account's state is pending
        /// (opening, switching, migrating). Treated like ``locked``.
        case unknown
        /// Encrypted, and the content key is not available.
        case locked
        /// Encrypted, and the content key for this account is available.
        case unlocked
    }

    /// How much of an account's content a system surface may show.
    public enum Disclosure: Int, Hashable, Sendable, Comparable {
        /// Nothing of the content, not even counts or that a task exists.
        case none
        /// That something happens (a reminder fires), without titles, notes, project or
        /// place names.
        case redacted
        /// Everything the integration showed in 1.0.
        case full

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The account the session determined this for: its local account ID, as the widgets'
    /// `SharedAccount`, the Watch's account key and `RouteOwner` carry it. `nil` only for
    /// ``legacy`` and ``unknown``.
    public var accountID: String?
    public var encryption: Encryption
    /// The user explicitly allowed decrypted content on system surfaces. No screen sets it
    /// yet; it exists so the default stays visibly off.
    public var allowsDecryptedExport: Bool

    public init(accountID: String?, encryption: Encryption, allowsDecryptedExport: Bool = false) {
        self.accountID = accountID.flatMap { $0.isEmpty ? nil : $0 }
        self.encryption = encryption
        self.allowsDecryptedExport = allowsDecryptedExport
    }

    /// The 1.0 behavior for any account: the account session has not connected a policy.
    /// Release builds use it until encrypted sessions ship.
    public static let legacy = IntegrationPrivacy(accountID: nil, encryption: .off)

    /// Nothing is known: everything is withheld.
    public static let unknown = IntegrationPrivacy(accountID: nil, encryption: .unknown)

    /// An account without OpenTodo encryption.
    public static func unencrypted(_ accountID: String) -> IntegrationPrivacy {
        IntegrationPrivacy(accountID: accountID, encryption: .off)
    }

    /// An account that is open without encryption and was reported as encrypted.
    public static func reported(_ accountID: String) -> IntegrationPrivacy {
        IntegrationPrivacy(accountID: accountID, encryption: .reported)
    }

    /// An encrypted account whose content key is not available.
    public static func locked(_ accountID: String) -> IntegrationPrivacy {
        IntegrationPrivacy(accountID: accountID, encryption: .locked)
    }

    /// An encrypted account whose content key is available.
    public static func unlocked(_ accountID: String, allowsDecryptedExport: Bool = false) -> IntegrationPrivacy {
        IntegrationPrivacy(accountID: accountID, encryption: .unlocked, allowsDecryptedExport: allowsDecryptedExport)
    }

    /// `true` for the unbound 1.0 policy (``legacy``).
    public var isLegacy: Bool { accountID == nil && encryption == .off }

    /// The policy without the report: ``legacy`` for a ``Encryption/reported`` account, any other as
    /// it is. For what still treats that account as an ordinary one: Dayline's own windows, and the
    /// shared folder, which has a rule of its own for it (`accountsWithheldFromExtensions`).
    public var ignoringReport: IntegrationPrivacy { encryption == .reported ? .legacy : self }

    /// Whether this policy speaks for `account`: ``legacy`` speaks for any account, every
    /// other value only for its own.
    public func covers(_ account: String?) -> Bool {
        if isLegacy { return true }
        guard let account, !account.isEmpty else { return false }
        return account == accountID
    }

    /// What may leave the app about `account`'s content. `nil` (no account) and another
    /// account get ``Disclosure/none`` unless the policy is ``legacy``.
    public func disclosure(for account: String?) -> Disclosure {
        guard covers(account) else { return .none }
        switch encryption {
        case .off: return .full
        case .reported, .unknown, .locked: return .none
        case .unlocked: return allowsDecryptedExport ? .full : .redacted
        }
    }

    /// Whether an integration may change `account`'s data now (a widget's completion, a
    /// shortcut, a notification's button, a change made on the Watch). Not while locked or
    /// unknown, and never for another account. What was queued stays queued. A reported account
    /// takes writes as before: they wait with its other unsent changes for the new sign-in.
    public func allowsWrites(for account: String?) -> Bool {
        guard covers(account) else { return false }
        switch encryption {
        case .off, .reported, .unlocked: return true
        case .unknown, .locked: return false
        }
    }

    /// Whether lists of `account`'s tasks (widgets, Watch, Spotlight, entity pickers) may be
    /// shown: only with ``Disclosure/full``.
    public func showsLists(for account: String?) -> Bool { disclosure(for: account) == .full }

    /// Whether notifications of `account` may name the task, its project or place: only
    /// with ``Disclosure/full``. A redacted notification still fires.
    public func showsTitles(for account: String?) -> Bool { disclosure(for: account) == .full }
}
