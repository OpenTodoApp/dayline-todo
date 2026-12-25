import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// A notification about a task that is still in Notification Center: a reminder, a snoozed one, a
/// follow-up, a team or a location notification. Its text can name the task, its project, a place
/// or a comment, so it has to go once a server restore took the task out of sight (issue #81,
/// ``ReminderCoordinator``).
public struct DeliveredTaskNotification: Hashable, Sendable {
    /// Every kind this app posts. Their identifiers differ, their user info names the task and the
    /// account with the same keys.
    private static let prefixes = [
        ReminderNotificationRequest.identifierPrefix, SnoozedReminderRequest.identifierPrefix,
        ReminderFollowUpRequest.identifierPrefix, TeamNotificationRequest.identifierPrefix,
        LocationNotificationRequest.identifierPrefix,
    ]

    public var identifier: String
    public var accountID: AccountID
    public var taskID: TaskID

    public init(identifier: String, accountID: AccountID, taskID: TaskID) {
        self.identifier = identifier
        self.accountID = accountID
        self.taskID = taskID
    }

    /// `nil` for any other notification, and for one that names no task or no account, or whose
    /// identifier contradicts the account: nothing says whose task it is about.
    public init?(identifier: String, userInfo: [AnyHashable: Any]) {
        guard let prefix = Self.prefixes.first(where: { identifier.hasPrefix($0) }),
            let task = userInfo[ReminderNotificationRequest.UserInfoKey.taskID] as? String, !task.isEmpty,
            let account = userInfo[ReminderNotificationRequest.UserInfoKey.accountID] as? String, !account.isEmpty,
            let owner = AccountNotificationIdentifier.owner(
                AccountID(rawValue: account), of: identifier, prefix: prefix)
        else { return nil }
        self.init(identifier: identifier, accountID: owner, taskID: TaskID(task))
    }
}
