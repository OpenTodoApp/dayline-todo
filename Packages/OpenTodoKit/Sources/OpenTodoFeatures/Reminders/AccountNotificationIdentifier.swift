import OpenTodoCredentials
import OpenTodoModel

/// The app passes a local account ID. The Watch checks the same format with its account key.
enum AccountNotificationIdentifier {
    static func owned(_ local: String, prefix: String, by account: AccountID?) -> String {
        NotificationIdentifier.owned(local, prefix: prefix, by: account?.rawValue)
    }

    static func local(_ identifier: String, prefix: String, of account: AccountID?) -> String? {
        NotificationIdentifier.local(identifier, prefix: prefix, of: account?.rawValue)
    }

    /// `account`, the one in a notification's user info, unless `identifier` contradicts it
    /// (``local(_:prefix:of:)``). Such a notification belongs to no account, so nothing acts on it.
    static func owner(_ account: AccountID?, of identifier: String, prefix: String) -> AccountID? {
        local(identifier, prefix: prefix, of: account) == nil ? nil : account
    }
}
