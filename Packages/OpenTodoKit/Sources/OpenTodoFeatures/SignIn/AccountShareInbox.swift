import Foundation
import OpenTodoCredentials
import OpenTodoExtensionBridge
import OpenTodoModel
import OpenTodoRepository

// Save to Inbox from the share sheet for an encrypted account (issue #81;
// docs/encrypted-share-inbox-1.1.md): the account session's side. It decides when the Share
// extension may seal a share, and when the app may open one. Everything that leaves the app is
// a public key and the account's random local ID.

/// What the open account allows for sealed shares now (``AccountSession/shareInboxAccess``).
public enum ShareInboxAccess: Hashable, Sendable {
    /// No encrypted account is open, or its session is blocked: no share can be sealed for it.
    case unavailable
    /// An encrypted account is open that is locked, not verified yet or paused. An address made
    /// for it before stays in use, but none is made and no share is opened.
    case keep(AccountID)
    /// The account is verified and unlocked in this session.
    case open(AccountID)
}

/// Opens the sealed shares of one unlocked account for its ``ExtensionCommandIntake``. It asks
/// the session again at every step, so it opens nothing any more once the account is locked,
/// signed out or no longer the open one.
public struct SealedShareReader: Sendable {
    package typealias Open = @Sendable (SealedShare) -> ExtensionCommand?

    /// The account whose shares it opens (``SharedAccount/id``).
    public let accountID: String
    /// Whether that account is verified and unlocked at this moment, in the repository its tasks
    /// would be stored in: a repository that was closed is not the account's any more, also when
    /// the account was opened again since.
    package let isUnlocked: @MainActor @Sendable (any Repository) -> Bool
    /// Reads the private key from the Keychain; `nil` while there is none, it cannot be read or
    /// the account is not unlocked in that repository. The caller drops what it gets after one pass.
    package let opener: @MainActor @Sendable (any Repository) -> Open?

    package init(
        accountID: String, isUnlocked: @escaping @MainActor @Sendable (any Repository) -> Bool,
        opener: @escaping @MainActor @Sendable (any Repository) -> Open?
    ) {
        self.accountID = accountID
        self.isUnlocked = isUnlocked
        self.opener = opener
    }
}

extension AccountSession {
    /// What the open account allows for sealed shares now. The same rule as for its App Intents
    /// (``isUnlocked(for:)``): a session that is only paused opens nothing.
    public var shareInboxAccess: ShareInboxAccess {
        guard contentExposure == .restricted, let account else { return .unavailable }
        switch encryptedSessionStatus {
        case .ordinary, .blocked: return .unavailable
        case .unlocked: return repository == nil ? .keep(account.id) : .open(account.id)
        case nil, .verifying, .locked, .transferPaused: return .keep(account.id)
        }
    }

    /// Brings the address the Share extension seals to in line with ``shareInboxAccess``: makes
    /// and publishes one for the unlocked account, and removes any other account's. The app
    /// calls it when an account opens or closes, when its encrypted session's status changes,
    /// and when it becomes active, which also tries again what failed. It does the same every
    /// time, and nothing without ``extensionContainer``.
    ///
    /// Nothing changes while the account list can't be read (``isWaitingForAccountStore``): the
    /// address may be the stored account's, whose key is safe. An account that signed in
    /// meanwhile lives in memory only and gets no address (``AccountManager/shareInboxKeys(for:)``).
    public func settleShareInbox() {
        guard let extensionContainer, !isWaitingForAccountStore else { return }
        switch shareInboxAccess {
        case .unavailable:
            _ = try? extensionContainer.withdrawShareInbox()
        case let .keep(account):
            _ = try? extensionContainer.withdrawShareInbox(exceptFor: account.rawValue)
        case let .open(account):
            publishShareInbox(for: account, in: extensionContainer)
        }
    }

    /// No suspension from the check of the session to the Keychain write: a sign-out runs on the
    /// main actor too, so no key is stored for an account whose items are being deleted.
    private func publishShareInbox(for account: AccountID, in container: SharedContainer) {
        #if canImport(CryptoKit)
        do {
            guard let keys = shareInboxKeys else { throw CredentialStoreError.unreadable }
            try container.publishShareInbox(keys.storedOrNew().address(for: account.rawValue))
        } catch let error as CredentialStoreError where error.isDeviceLocked {
            // The key is only out of reach until the device is unlocked: what is sealed to it
            // meanwhile can be opened then.
            _ = try? container.withdrawShareInbox(exceptFor: account.rawValue)
        } catch {
            // Nobody could open a new share: the share sheet offers the text to copy instead.
            _ = try? container.withdrawShareInbox()
        }
        #endif
    }

    /// What opens the unlocked account's sealed shares; `nil` in every other state.
    public func sealedShareReader() -> SealedShareReader? {
        #if canImport(CryptoKit)
        guard case let .open(account) = shareInboxAccess else { return nil }
        return SealedShareReader(
            accountID: account.rawValue,
            isUnlocked: { [weak self] in self?.mayOpenShares(of: account, in: $0) ?? false },
            opener: { [weak self] repository in
                guard let self, self.mayOpenShares(of: account, in: repository),
                    let key = try? self.shareInboxKeys?.stored()
                else { return nil }
                return { share in key.open(share, for: account.rawValue) }
            })
        #else
        return nil
        #endif
    }

    /// Whether `account` is still the open one, `target` its open repository, and the account
    /// unlocked. Takes over the encrypted session's status first, which otherwise arrives a
    /// moment later.
    private func mayOpenShares(of account: AccountID, in target: any Repository) -> Bool {
        updateEncryptedSessionStatus()
        guard shareInboxAccess == .open(account), let repository else { return false }
        return (repository as AnyObject) === (target as AnyObject)
    }
}
