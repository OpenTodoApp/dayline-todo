import Foundation
import OpenTodoModel

/// A tap or a button on a reminder notification as the Watch app receives it (issue #27).
///
/// The Watch schedules no notification of its own (no second, parallel alarm): it shows
/// the iPhone's local reminder notifications, with the iPhone's buttons. When watchOS hands
/// a response to the Watch app instead of the iPhone app (a tap on the notification opens
/// the Watch app), the Watch reads it here: Open shows the task, Complete queues a Watch
/// command, which the iPhone performs through its Repository like any change made on the
/// Watch. The identifiers and keys are the ones the iPhone app writes
/// (`ReminderNotificationRequest` and `ReminderNotificationAction` in OpenTodoFeatures;
/// a test keeps them equal).
///
/// The iPhone's follow-up notifications (`ReminderFollowUpRequest`, issue #239: Complete on
/// a reminder could not complete) reach the Watch the same way. Their only button is Open,
/// a foreground action, which watchOS handles on the device where it was chosen, so Open
/// on the Watch reaches the Watch app; a tap or Open shows the task like a reminder's
/// (issue #248). A follow-up never completes anything.
///
/// The iPhone's location notifications (`LocationNotificationRequest`, issue #93) are
/// iPhone local notifications too and are forwarded the same way (issue #263). Their
/// buttons are Done and Dismiss, or Open and Dismiss when Done could do nothing. Done and
/// Dismiss are background actions, which run on the iPhone; Open is the time reminders'
/// Open, a foreground action. A tap or Open shows the task like a reminder's; Done and
/// Dismiss are never read on the Watch, so the Watch never completes a task from a
/// location notification.
///
/// A snoozed reminder (`SnoozedReminderRequest`, issue #336) is the reminder shown again
/// later, with the same buttons: the Watch reads it as a reminder. Its snooze buttons are
/// background actions, which run on the iPhone, so the Watch never reads them.
public enum WatchReminderResponse: Hashable, Sendable {
    /// Show the task.
    case open(TaskID)
    /// Complete the task.
    case complete(TaskID)

    /// The prefix of every reminder notification's identifier.
    public static let identifierPrefix = "opentodo.reminder."
    /// The prefix of every follow-up's identifier (`ReminderFollowUpRequest`).
    public static let followUpIdentifierPrefix = "opentodo.followup."
    /// The prefix of every location notification's identifier (`LocationNotificationRequest`).
    public static let locationIdentifierPrefix = "opentodo.location."
    /// The prefix of every snoozed reminder's identifier (`SnoozedReminderRequest`, issue #336).
    public static let snoozeIdentifierPrefix = "opentodo.snooze."
    /// The user-info key of the task.
    public static let taskIDKey = "opentodo.taskID"
    /// The user-info key of the account the notification belongs to: the app's local
    /// account ID, which is also the account's key on the wire (``TodaySnapshot/accountKey``).
    public static let accountIDKey = "opentodo.accountID"
    /// The user-info key of the task's due date when the notification was scheduled,
    /// `YYYY-MM-DD`.
    public static let dueDateKey = "opentodo.dueDate"
    /// Which task the notification is about where another one had its ID
    /// (``TaskNamesake/mark``, issue #81); no key otherwise.
    public static let namesakeKey = "opentodo.namesake"
    /// The Complete button.
    public static let completeAction = "opentodo.action.complete"
    /// The Open button.
    public static let openAction = "opentodo.action.open"

    /// The response, or `nil` when the notification is not a reminder, follow-up or
    /// location notification of this app, names no task, or the action is not one of its
    /// buttons (dismissing it, for example). Only a reminder's Complete completes: a
    /// follow-up or a location notification only opens its task (a location notification's
    /// Done and Dismiss run on the iPhone).
    /// - Parameter isDefaultAction: The notification itself was tapped.
    public init?(identifier: String, actionIdentifier: String, isDefaultAction: Bool, userInfo: [AnyHashable: Any]) {
        // A mirrored notification can outlive the account that scheduled it. Check the
        // identifier against the payload before the delegate checks the open account.
        guard let prefix = Self.prefix(of: identifier),
            let local = NotificationIdentifier.local(
                identifier, prefix: prefix, of: Self.accountKey(fromUserInfo: userInfo)),
            let taskID = userInfo[Self.taskIDKey] as? String, !taskID.isEmpty,
            prefix == Self.followUpIdentifierPrefix
                ? local == prefix + taskID
                : NotificationIdentifier.matchesReminder(
                    userInfo["opentodo.reminderID"], local: local, prefix: prefix,
                    snoozed: prefix == Self.snoozeIdentifierPrefix)
        else { return nil }
        if isDefaultAction || actionIdentifier == Self.openAction {
            self = .open(TaskID(taskID))
        } else if actionIdentifier == Self.completeAction,
            prefix == Self.identifierPrefix || prefix == Self.snoozeIdentifierPrefix
        {
            self = .complete(TaskID(taskID))
        } else {
            return nil
        }
    }

    private static func prefix(of identifier: String) -> String? {
        [identifierPrefix, snoozeIdentifierPrefix, followUpIdentifierPrefix, locationIdentifierPrefix]
            .first { identifier.hasPrefix($0) }
    }

    /// Which of the iPhone's notifications the Watch app reads.
    public enum Kind: Hashable, Sendable {
        /// A time reminder, or a snoozed one: shown with its sound while the Watch app is
        /// in front.
        case reminder
        /// A follow-up: shown without a sound, as on the iPhone.
        case followUp
        /// A location notification: shown with its sound, as on the iPhone.
        case location

        /// The kind of a notification, or `nil` for one the Watch app does not read
        /// (another app's).
        public init?(identifier: String) {
            switch WatchReminderResponse.prefix(of: identifier) {
            case WatchReminderResponse.followUpIdentifierPrefix: self = .followUp
            case WatchReminderResponse.locationIdentifierPrefix: self = .location
            case .some: self = .reminder
            case nil: return nil
            }
        }

        /// Whether it plays a sound when shown while the Watch app is in front.
        public var playsSound: Bool { self != .followUp }
    }

    /// The task the response is about.
    public var taskID: TaskID {
        switch self {
        case let .open(taskID), let .complete(taskID): taskID
        }
    }

    /// The account a notification names (``accountIDKey``); `nil` for an older notification
    /// without an owner. The Watch delegate drops unowned responses.
    public static func accountKey(fromUserInfo userInfo: [AnyHashable: Any]) -> String? {
        guard let key = userInfo[accountIDKey] as? String, !key.isEmpty else { return nil }
        return key
    }

    /// The due date a notification names (``dueDateKey``): of a repeating task, the occurrence it
    /// reminded of. `nil` for a task without one and for an older notification.
    public static func due(fromUserInfo userInfo: [AnyHashable: Any]) -> CalendarDay? {
        (userInfo[dueDateKey] as? String).flatMap { CalendarDay($0) }
    }

    /// ``namesakeKey`` of the notification.
    public static func namesake(fromUserInfo userInfo: [AnyHashable: Any]) -> String? {
        userInfo[namesakeKey] as? String
    }

    /// Whether the Watch may act on this response, of a notification that names
    /// `notificationAccount`, while the iPhone app has `phoneAccount` open (issue #60).
    ///
    /// A task ID is only unique within its account, and a notification can outlive the
    /// account that scheduled it (it is still on the Watch after the iPhone switched).
    /// Legacy notifications without an account cannot identify a task safely.
    public func isAllowed(notificationAccount: String?, phoneAccount: WatchPhoneAccount) -> Bool {
        guard case let .account(open) = phoneAccount, !open.isEmpty else { return false }
        return notificationAccount == open
    }
}
