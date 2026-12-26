import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// The open account as Add Task names it in Shortcuts and Siri while several accounts are
/// signed in (issue #60). Two accounts can have a project of the same name, and each has an
/// Inbox, so the project picker and the answer say whose it is.
///
/// Whether a name may be shown at all right now (a locked device, a locked or replaced
/// account) is the caller's to decide, at each use.
public struct IntentAccountName: Hashable, Sendable {
    /// The name the server switcher shows (``ServerFavorites/displayName(for:)``): the one
    /// given on this device, else the user's, with the server's address where nothing else
    /// tells two accounts apart. For an answer that is said once.
    public let spoken: String
    /// The name for what Shortcuts keeps with a saved project. A shortcut syncs through
    /// iCloud and can be shared, so a name with the server's address is `nil` here.
    public let saved: String?

    /// `nil` with a single account, for the demo and the fixtures, for an account that is not
    /// in `accounts`, and for one that is encrypted, was reported as such or is not known to be
    /// unencrypted.
    ///
    /// - Parameter accounts: Every account signed in on this device.
    @MainActor
    public init?(of owner: RouteOwner, among accounts: [StoredAccount], in favorites: ServerFavorites) {
        guard accounts.count > 1, case let .account(id) = owner,
            let account = accounts.first(where: { $0.id == id }), account.account.encryptionEnabled == false,
            !account.isWithheldFromExtensions
        else { return nil }
        let name = favorites.displayName(for: account)
        spoken = name
        let includesAddress = accounts.contains {
            name.range(of: $0.account.server.displayName, options: .caseInsensitive) != nil
        }
        saved = includesAddress ? nil : name
    }
}
