import Foundation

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
package enum NotificationIdentifier {
    private static let ownedMark = "a1/"

    /// `local`, an identifier of an earlier build, with its account; unchanged without one.
    package static func owned(_ local: String, prefix: String, by account: String?) -> String {
        guard let start = start(prefix: prefix, account: account) else { return local }
        return "\(start)\(local.dropFirst(prefix.count))"
    }

    /// `identifier` without its account, as an earlier build wrote it. `nil` when it is damaged
    /// or names another account than `account`, the one in the notification's user info. An
    /// earlier build's own identifier names none, so its user info alone says whose it is.
    package static func local(_ identifier: String, prefix: String, of account: String?) -> String? {
        guard identifier.hasPrefix(prefix), identifier.count > prefix.count else { return nil }
        guard identifier.dropFirst(prefix.count).contains("/") else { return identifier }
        guard let start = start(prefix: prefix, account: account), identifier.hasPrefix(start),
            identifier.count > start.count, !identifier.dropFirst(start.count).contains("/")
        else { return nil }
        return "\(prefix)\(identifier.dropFirst(start.count))"
    }

    /// Snoozes name just the reminder. Time and location notifications append the
    /// firing time. Split at the last dot because the reminder ID can itself contain dots.
    package static func matchesReminder(
        _ value: Any?, local: String, prefix: String, snoozed: Bool = false
    ) -> Bool {
        guard let value else { return true }  // Older payloads may only identify the task.
        guard let reminder = value as? String, !reminder.isEmpty else { return false }
        if snoozed { return local == prefix + reminder }
        guard let dot = local.lastIndex(of: "."), Int64(local[local.index(after: dot)...]) != nil else {
            return false
        }
        return local[..<dot] == prefix + reminder
    }

    /// Base64 has no dot, so the first one ends the account.
    private static func start(prefix: String, account: String?) -> String? {
        guard let account, !account.isEmpty else { return nil }
        return "\(prefix)\(ownedMark)\(Data(account.utf8).base64EncodedString())."
    }
}
