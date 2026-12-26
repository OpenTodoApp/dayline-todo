import OpenTodoCredentials
import OpenTodoModel

// What Spotlight, Siri and Shortcuts, the Watch and the notifications may have of the open account,
// decided by the session (issue #81). A report that the account is encrypted now has a rule of its
// own here. ``AccountSession/contentExposure`` can't say it: that one also decides that the drafts
// are kept in memory only, whether the outbox may be opened for another account and how the
// database is opened, and until the new sign-in none of that changes.

extension AccountSession {
    /// Whether the open account was signed in to without encryption and its server has said since that
    /// it is encrypted (``StoredAccount/encryptionReported``). Until a new sign-in settles it, also
    /// after a restart and while another account was open in between.
    ///
    /// Read from ``enrolledAccounts``, which has a report as soon as it is stored. ``account`` learns
    /// of one of this launch only when a sign-out takes it off that list.
    var isReportedEncrypted: Bool {
        guard contentExposure == .allowed, let account else { return false }
        return (enrolledAccounts.first { $0.id == account.id } ?? account).encryptionReported == true
    }

    /// Whether `owner`'s account was reported as encrypted and no new sign-in has settled it yet, also
    /// while another account is open. For an answer that comes after a switch, when the policy already
    /// speaks for the next account.
    public func isReportedEncrypted(_ owner: RouteOwner) -> Bool {
        enrolledAccounts.contains { .account($0.id) == owner && $0.encryptionReported == true }
    }

    /// The policy for the integrations that keep or send a copy outside the app's process. Ask again
    /// with ``onRepositoryChange`` and ``onConnectedAccountsChange``.
    ///
    /// An encrypted account's database may hold decrypted registers, even before its first exchange,
    /// so its policy stays unknown for the whole session, unlocked or not.
    public var integrationPrivacy: IntegrationPrivacy {
        if contentExposure == .restricted { return .unknown }
        guard isReportedEncrypted, let account else { return .legacy }
        return .reported(account.id.rawValue)
    }

    /// What the notifications and the app icon's count may do with the open account now.
    /// ``onEncryptedSessionStatusChange`` says when to ask again, and for a report
    /// ``onConnectedAccountsChange``.
    public var notificationPrivacy: NotificationPrivacy {
        if isReportedEncrypted, let account { return .reported(account.id) }
        return NotificationPrivacy(
            account: account?.id, exposure: contentExposure, status: encryptedSessionStatus,
            wasUnlocked: encryptedSessionWasUnlocked)
    }
}
