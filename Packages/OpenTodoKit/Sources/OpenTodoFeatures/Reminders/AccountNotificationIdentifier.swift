import Foundation
import OpenTodoCredentials

/// How the identifier of a system notification names its account (issue #60).
///
/// A task or reminder ID is unique only within its account, and the system replaces a
/// notification by another one with the same identifier. Up to Dayline 1.0 an identifier was
/// `<prefix><name>`, for example `opentodo.reminder.<reminder id>.<time>`. It now is
///
/// `<prefix>a1/<account>.<name>`
///
/// - The prefix is the same, so the Watch app and an earlier build still tell the kinds apart.
/// - `<account>` is the app's random local account ID, which the user info holds anyway, in
///   Base64. No server name, address or text goes into an identifier.
/// - No server ID contains a slash, so an earlier build's identifier is never taken for one
///   that names an account.
enum AccountNotificationIdentifier {
    private static let ownedMark = "a1/"

    /// `local`, an identifier of an earlier build, with its account; unchanged without one.
    static func owned(_ local: String, prefix: String, by account: AccountID?) -> String {
        guard let start = start(prefix: prefix, account: account) else { return local }
        return "\(start)\(local.dropFirst(prefix.count))"
    }

    /// `identifier` without its account, as an earlier build wrote it. `nil` when it is damaged
    /// or names another account than `account`, the one in the notification's user info. An
    /// earlier build's own identifier names none, so its user info alone says whose it is.
    static func local(_ identifier: String, prefix: String, of account: AccountID?) -> String? {
        guard identifier.hasPrefix(prefix), identifier.count > prefix.count else { return nil }
        guard identifier.dropFirst(prefix.count).contains("/") else { return identifier }
        guard let start = start(prefix: prefix, account: account), identifier.hasPrefix(start),
            identifier.count > start.count
        else { return nil }
        return "\(prefix)\(identifier.dropFirst(start.count))"
    }

    /// `account`, the one in a notification's user info, unless `identifier` contradicts it
    /// (``local(_:prefix:of:)``). Such a notification belongs to no account, so nothing acts on it.
    static func owner(_ account: AccountID?, of identifier: String, prefix: String) -> AccountID? {
        local(identifier, prefix: prefix, of: account) == nil ? nil : account
    }

    /// Base64 has no dot, so the first one ends the account.
    private static func start(prefix: String, account: AccountID?) -> String? {
        guard let account, !account.rawValue.isEmpty else { return nil }
        return "\(prefix)\(ownedMark)\(Data(account.rawValue.utf8).base64EncodedString())."
    }
}
