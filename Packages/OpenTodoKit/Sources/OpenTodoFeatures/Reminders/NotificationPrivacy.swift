import OpenTodoCredentials

/// What this device's local notifications and the app icon's count may do with one account
/// (issue #81). The widgets, Siri, Spotlight and the Watch follow ``IntegrationPrivacy``
/// instead and stay withheld for an encrypted account, also once it is unlocked. Only the
/// number a withheld Today widget shows follows this one, as the icon's does
/// (``access(forAccountID:)``).
///
/// The system keeps every notification in its own storage and shows it on the Lock Screen, so
/// an encrypted account's say only that a reminder is due: a fixed title and the reminder's
/// own time, with random IDs to find the task again
/// (``ReminderNotificationRequest/withoutContent()``).
public struct NotificationPrivacy: Hashable, Sendable {
    /// What is allowed, from nothing to everything.
    public enum Access: Int, Hashable, Sendable, Comparable {
        /// Nothing: what is pending or delivered is removed, the icon shows no number, and no
        /// button or tap does anything.
        case withheld
        /// This launch has not unlocked the account. A key counts only for the app process that
        /// unlocked with it, so every start of the app begins here, also one in the background
        /// that the user never sees. The reminders the last unlocked session scheduled stay,
        /// since they name nothing. Nothing new is scheduled, the icon shows no number, and a
        /// button reads and writes nothing of the account.
        case locked
        /// As ``locked``, but the server has not answered yet whether the account is unlocked:
        /// the icon keeps its number, and a button waits for the answer.
        case waiting
        /// Unlocked: reminders, team notifications and the count, without any content.
        case contentFree
        /// Everything Show Task Titles allows: an account without encryption.
        case full

        public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The account this was determined for; `nil` for any (``unencrypted``).
    private let account: AccountID?
    private let access: Access

    private init(account: AccountID?, access: Access) {
        self.account = account
        self.access = access
    }

    /// Any account without end-to-end encryption.
    public static let unencrypted = NotificationPrivacy(account: nil, access: .full)

    /// - Parameters:
    ///   - exposure: Whether the open session may hold decrypted content.
    ///   - status: Where its encrypted session stands.
    ///   - wasUnlocked: This session was unlocked before, so ``EncryptedSessionStatus/locked``
    ///     means that its key stopped working, not that the app has just started.
    public init(
        account: AccountID?, exposure: AccountContentExposure, status: EncryptedSessionStatus?, wasUnlocked: Bool
    ) {
        guard exposure == .restricted else {
            self = .unencrypted
            return
        }
        let access: Access =
            switch status {
            case nil, .verifying: .waiting
            case .locked: wasUnlocked ? .withheld : .locked
            case .unlocked: .contentFree
            // The windows cover the content until a readable reply comes; the key is still good.
            case .transferPaused(.invalidResponse): .waiting
            case .transferPaused: .contentFree
            case .ordinary, .blocked: .withheld
            }
        self.init(account: account, access: account == nil ? .withheld : access)
    }

    /// What `account` may have: nothing when this was determined for another one.
    public func access(for account: AccountID?) -> Access {
        self.account == nil || self.account == account ? access : .withheld
    }

    /// ``access(for:)`` for an account by its local ID, as the extensions' shared folder names
    /// it (`SharedAccount`).
    public func access(forAccountID id: String) -> Access {
        access(for: AccountID(rawValue: id))
    }
}

extension AccountSession {
    /// What the notifications and the app icon's count may do with the open account now.
    /// ``onEncryptedSessionStatusChange`` says when to ask again.
    public var notificationPrivacy: NotificationPrivacy {
        NotificationPrivacy(
            account: account?.id, exposure: contentExposure, status: encryptedSessionStatus,
            wasUnlocked: encryptedSessionWasUnlocked)
    }
}
