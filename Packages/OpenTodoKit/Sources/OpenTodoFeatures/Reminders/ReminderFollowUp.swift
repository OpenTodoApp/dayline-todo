import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// A short local notification that says why Done or Complete on a reminder notification
/// completed nothing (issue #239). The system removes a notification once one of its
/// buttons is used, so without it the user would see nothing at all.
///
/// Posted at once, only for the outcomes the user can understand and act on: a repeating task
/// whose occurrence needs a connection (``Reason/needsConnection``), a notification whose
/// occurrence has moved on (``Reason/occurrenceMoved``), an encrypted account that is not
/// unlocked (``Reason/accountLocked``), and an account that is not open and can't be used now
/// (``Reason/accountUnavailable``). Nothing is retried in the background: opening the task
/// and completing it there is the way to try again. Tapping the follow-up, or its Open
/// button (the time reminders' Open-only category, ``category``), opens the task.
public struct ReminderFollowUpRequest: Hashable, Sendable {
    /// Every follow-up's identifier starts with it. It differs from the time reminders'
    /// prefix (``ReminderNotificationRequest/identifierPrefix``), so their scheduler never
    /// touches a follow-up, and from the location notifications'.
    public static let identifierPrefix = "opentodo.followup."

    /// Why nothing was completed.
    public enum Reason: String, CaseIterable, Hashable, Sendable {
        /// The task repeats, and completing its occurrence needs the server, which could
        /// not be reached (the client never plans the next date itself; server-contract.md
        /// D9). Nothing was written.
        case needsConnection = "needs-connection"
        /// The task repeats and no longer stands on the occurrence the notification was
        /// about: completed, skipped or moved since. Nothing was written.
        case occurrenceMoved = "occurrence-moved"
        /// The account is encrypted and was not unlocked since the app started (issue #81).
        /// Nothing was read or written.
        case accountLocked = "account-locked"
        /// The account is not open, and its data can't be used now: it needs a new sign-in, it
        /// never said whether it is encrypted, or its database can't be opened (issue #60).
        /// Nothing was read or written.
        case accountUnavailable = "account-unavailable"
    }

    public var reason: Reason
    public var taskID: TaskID
    /// The task's title, or `nil` for the generic text: titles are off, or the title is
    /// end-to-end encrypted (the same rule as the reminder notifications).
    public var title: String?
    /// The account the task belongs to; `nil` when the notification that was acted on
    /// named none (legacy data). A tap opens the task only while that account
    /// is open (``ReminderResponseHandler/openFollowUp(identifier:target:)``).
    public var accountID: AccountID?

    public init(reason: Reason, taskID: TaskID, title: String?, accountID: AccountID? = nil) {
        self.reason = reason
        self.taskID = taskID
        self.title = title
        self.accountID = accountID
    }

    /// The follow-up for Complete on a time reminder, or `nil` when the outcome needs none:
    /// it completed the task, opened it, or did nothing the user could act on (another
    /// account, a task that is gone, a write this client refuses, a store that failed).
    /// - Parameters:
    ///   - task: The task as stored when the button was used; its title is shown only with
    ///     `showsTitles` and when it is not encrypted.
    ///   - account: The account that scheduled the notification.
    public init?(
        after outcome: ReminderResponseOutcome, task: TaskItem?, showsTitles: Bool, account: AccountID?
    ) {
        guard case .ignored(let ignored) = outcome, let task else { return nil }
        switch ignored {
        case .needsConnection: self.init(.needsConnection, task: task, showsTitles: showsTitles, account: account)
        case .occurrenceMoved: self.init(.occurrenceMoved, task: task, showsTitles: showsTitles, account: account)
        case .notReminder, .signedOut, .accountUnavailable, .accountLocked, .otherAccount, .taskGone, .cannotComplete,
            .notStored, .cannotMove, .reminderChanged:
            return nil
        }
    }

    /// The follow-up for Done on a location notification, or `nil` when the outcome needs
    /// none (Dismiss, a completion, a task that is gone, completed already, or repeating
    /// without a date, whose notification has no Done since issue #240).
    public init?(after outcome: LocationReminderActionOutcome, task: TaskItem?, showsTitles: Bool) {
        guard let task else { return nil }
        switch outcome {
        case .needsConnection: self.init(.needsConnection, task: task, showsTitles: showsTitles, account: nil)
        case .occurrenceMoved: self.init(.occurrenceMoved, task: task, showsTitles: showsTitles, account: nil)
        case .completed, .dismissed, .unchanged, .notFound, .repeats, .notStored: return nil
        }
    }

    private init(_ reason: Reason, task: TaskItem, showsTitles: Bool, account: AccountID?) {
        self.init(
            reason: reason, taskID: task.id, title: showsTitles && !task.isTitleEncrypted ? task.title : nil,
            accountID: account)
    }

    /// `opentodo.followup.a1/<account>.<task id>` (``AccountNotificationIdentifier``, issue
    /// #60): one per task of an account, so a second follow-up for the same task replaces the
    /// first instead of piling up.
    public var identifier: String {
        AccountNotificationIdentifier.owned(localIdentifier, prefix: Self.identifierPrefix, by: accountID)
    }

    /// `opentodo.followup.<task id>`: the identifier up to Dayline 1.0. A follow-up of that
    /// build about the same task is replaced too (``replaces(identifier:userInfo:)``).
    public var localIdentifier: String { Self.identifierPrefix + taskID.rawValue }

    /// Whether a delivered notification is an earlier build's follow-up about the same task of
    /// the same account: the system does not replace it by itself, since its identifier names
    /// no account. One whose user info names none either may be another account's, so it stays.
    public func replaces(identifier: String, userInfo: [AnyHashable: Any]) -> Bool {
        guard let accountID, identifier == localIdentifier, identifier != self.identifier else { return false }
        return Self.target(fromUserInfo: userInfo)?.accountID == accountID
    }

    public static func isFollowUpIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    /// Open alone: tapping or Open shows the task, where it can be completed again. No
    /// button offers a write.
    public var category: ReminderNotificationCategory { .openOnly }

    /// Whether a response to a follow-up opens its task: a tap on it, or Open. Dismissing
    /// it does nothing.
    public static func opensTask(actionIdentifier: String, isDefaultAction: Bool) -> Bool {
        isDefaultAction || actionIdentifier == ReminderNotificationAction.open.rawValue
    }

    // MARK: - User info

    public enum UserInfoKey {
        /// The same key as a reminder's, so the task reads the same way.
        public static let taskID = ReminderNotificationRequest.UserInfoKey.taskID
        public static let accountID = ReminderNotificationRequest.UserInfoKey.accountID
        public static let reason = "opentodo.followUpReason"
    }

    /// Strings only (property-list values). The title is not stored: it is in the text.
    public var userInfo: [String: String] {
        var info = [UserInfoKey.taskID: taskID.rawValue, UserInfoKey.reason: reason.rawValue]
        if let accountID { info[UserInfoKey.accountID] = accountID.rawValue }
        return info
    }

    /// The task and account a delivered follow-up names, for opening it; `nil` when its
    /// user info is not a follow-up's.
    public static func target(fromUserInfo userInfo: [AnyHashable: Any]) -> (taskID: TaskID, accountID: AccountID?)? {
        guard let taskID = userInfo[UserInfoKey.taskID] as? String, !taskID.isEmpty,
            (userInfo[UserInfoKey.reason] as? String).flatMap(Reason.init(rawValue:)) != nil
        else { return nil }
        return (TaskID(taskID), (userInfo[UserInfoKey.accountID] as? String).map { AccountID(rawValue: $0) })
    }
}

/// Shows follow-ups (``ReminderFollowUpRequest``). The app implements it with
/// `UNUserNotificationCenter`; tests use a fake.
public protocol ReminderFollowUpPoster: Sendable {
    /// Shows the follow-up now; one for the same task replaces it.
    func post(_ followUp: ReminderFollowUpRequest) async
    /// Removes every delivered follow-up (another account, sign-out).
    func removeAllFollowUps() async
    /// A switch keeps delivered follow-ups for accounts that are still connected.
    func removeFollowUps(except connected: Set<AccountID>) async
}

extension ReminderFollowUpPoster {
    public func removeFollowUps(except connected: Set<AccountID>) async {
        if connected.isEmpty { await removeAllFollowUps() }
    }
}
