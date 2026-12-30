import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// One location reminder that fired, as the app hands it to the system: a local
/// notification shown at once, with the actions Done and Dismiss (WP-46, issue #93), or
/// with Open and Dismiss when Done could not complete the task (``offersDone``, issues #240
/// and #243).
///
/// Upstream docs/location-reminders.md v1.15.0: "The notification offers **Done**, which
/// completes the task, and **Dismiss**, which turns this reminder off on all your devices.
/// Both work offline and sync later."
public struct LocationNotificationRequest: Hashable, Sendable {
    /// Every identifier of a location notification starts with it. It differs from the
    /// time reminders' prefix (``ReminderNotificationRequest/identifierPrefix``), so their
    /// scheduler never touches a location notification.
    public static let identifierPrefix = "opentodo.location."
    /// The notification category with the two actions (Done and Dismiss).
    public static let categoryIdentifier = "opentodo.location-reminder"
    /// The notification category with Open and Dismiss, for a notification without Done
    /// (``AppNotificationCategory/locationWithoutDone``, issue #243).
    public static let categoryWithoutDoneIdentifier = "opentodo.location-reminder.without-done"

    /// The notification's actions.
    public enum Action: String, CaseIterable, Hashable, Sendable {
        /// Completes the task (with its open subtasks, as in the lists).
        case done = "opentodo.location.done"
        /// Turns this reminder off on all devices (`dismissed_at`).
        case dismiss = "opentodo.location.dismiss"
    }

    public var accountID: AccountID?
    public var reminderID: ReminderID
    public var taskID: TaskID
    public var direction: LocationReminderDirection
    /// When it fired.
    public var firedAt: Date
    /// The task's title, or `nil` for the discreet text ("OpenTodo reminder"): titles are
    /// off, or the title is end-to-end encrypted.
    public var title: String?
    /// The place's name or address; only with titles on.
    public var placeName: String?
    /// For a repeating task, the occurrence it fired for (the series' current due date,
    /// ``TaskItem/currentOccurrence``): Done completes that occurrence only (issue #235).
    /// `nil` for every other task. Kept on this device only, never sent.
    public var occurrence: CalendarDay?
    /// Whether the notification offers Done (``offersDone(for:at:)``). Without it, the
    /// notification offers Open and Dismiss (``category``).
    public var offersDone: Bool
    /// ``ReminderSnapshot/namesakes`` of the task, for the buttons (issue #81).
    public var namesake: String?

    public init(
        reminderID: ReminderID, taskID: TaskID, direction: LocationReminderDirection, firedAt: Date, title: String?,
        placeName: String?, occurrence: CalendarDay? = nil, offersDone: Bool = true, namesake: String? = nil
    ) {
        self.reminderID = reminderID
        self.taskID = taskID
        self.direction = direction
        self.firedAt = firedAt
        self.title = title
        self.placeName = placeName
        self.occurrence = occurrence
        self.offersDone = offersDone
        self.namesake = namesake
    }

    /// The request for `region` firing at `date`; the task's title and the place only when
    /// `showsTitles` is on ("**OpenTodo reminder** for an encrypted account or with task
    /// names off", upstream docs/ios-app.md). `task` is the reminder's task as stored when
    /// it fires: a repeating task's notification names its current occurrence, and offers
    /// Done only when it has one (``offersDone(for:at:)``).
    public init(_ region: WatchedRegion, firedAt date: Date, showsTitles: Bool, task: TaskItem? = nil) {
        self.init(
            reminderID: region.reminderID, taskID: region.taskID, direction: region.direction, firedAt: date,
            title: showsTitles ? region.taskTitle : nil,
            placeName: showsTitles && region.taskTitle != nil ? region.placeName : nil,
            occurrence: task?.currentOccurrence, offersDone: task.map { Self.offersDone(for: $0, at: date) } ?? true)
    }

    /// Whether Done can do anything for `task`, decided when the notification is posted, as
    /// a time reminder's Complete (``ReminderSelection/canComplete(_:from:at:)``). A task
    /// that does not repeat: unless completing it is a write this client refuses. A
    /// repeating task completes its current occurrence (issue #235), so only while it has
    /// one: a series without a due date has none, and Done would write nothing
    /// (``LocationReminderActionOutcome/repeats``, issue #240).
    public static func offersDone(for task: TaskItem, at date: Date) -> Bool {
        guard task.isRecurring else { return task.unsupportedWrite(for: .complete(task, at: date)) == nil }
        return task.canActOnOccurrence
    }

    /// The category the notification is posted with: the one with Done and Dismiss, or,
    /// without ``offersDone``, the one with Open and Dismiss
    /// (``AppNotificationCategory/locationWithoutDone``, issue #243): no button offers an
    /// action that would do nothing, and Dismiss still turns the reminder off.
    public var category: AppNotificationCategory {
        offersDone ? .location : .locationWithoutDone
    }

    /// Whether a response to a location notification opens its task: a tap on the
    /// notification (`isDefaultAction`), or Open of the category without Done
    /// (``category``). Done and Dismiss are ``Action``s; dismissing the notification does
    /// nothing.
    public static func opensTask(actionIdentifier: String, isDefaultAction: Bool) -> Bool {
        isDefaultAction || actionIdentifier == ReminderNotificationAction.open.rawValue
    }

    /// `opentodo.location.a1/<account>.<reminder id>.<fired in Unix ms>`
    /// (``AccountNotificationIdentifier``, issue #60): each firing is its own notification. Up
    /// to Dayline 1.0, and without an account, `opentodo.location.<reminder id>.<fired in Unix
    /// ms>`.
    public var identifier: String {
        let milliseconds = Int64((firedAt.timeIntervalSince1970 * 1_000).rounded())
        return AccountNotificationIdentifier.owned(
            "\(Self.identifierPrefix)\(reminderID.rawValue).\(milliseconds)", prefix: Self.identifierPrefix,
            by: accountID)
    }

    public static func isLocationIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    // MARK: - User info

    public enum UserInfoKey {
        /// The same keys as a time reminder's, so opening either shows the task
        /// (``ReminderNotificationRequest/taskID(fromUserInfo:)``).
        public static let reminderID = ReminderNotificationRequest.UserInfoKey.reminderID
        public static let taskID = ReminderNotificationRequest.UserInfoKey.taskID
        public static let direction = "opentodo.direction"
        /// ``LocationNotificationRequest/occurrence`` as `YYYY-MM-DD`; only for a repeating task.
        public static let occurrence = "opentodo.occurrence"
    }

    /// Strings only (property-list values).
    public var userInfo: [String: String] {
        var info = [
            UserInfoKey.reminderID: reminderID.rawValue,
            UserInfoKey.taskID: taskID.rawValue,
            UserInfoKey.direction: direction.rawValue,
        ]
        if let accountID { info[ReminderNotificationRequest.UserInfoKey.accountID] = accountID.rawValue }
        if let occurrence { info[UserInfoKey.occurrence] = occurrence.description }
        if let namesake { info[ReminderNotificationRequest.UserInfoKey.namesake] = namesake }
        return info
    }

    public static func owner(in userInfo: [AnyHashable: Any]) -> AccountID? {
        guard let id = userInfo[ReminderNotificationRequest.UserInfoKey.accountID] as? String, !id.isEmpty else {
            return nil
        }
        return AccountID(rawValue: id)
    }

    /// The account a delivered notification belongs to: the one in its user info. `nil` also
    /// when its identifier is damaged or names another account, so no action or tap may do
    /// anything (issue #60).
    public static func owner(of identifier: String, userInfo: [AnyHashable: Any]) -> AccountID? {
        guard let account = owner(in: userInfo),
            let local = AccountNotificationIdentifier.local(identifier, prefix: identifierPrefix, of: account),
            NotificationIdentifier.matchesReminder(
                userInfo[UserInfoKey.reminderID], local: local, prefix: identifierPrefix)
        else { return nil }
        return account
    }

    /// The reminder and task a delivered notification names, for its actions.
    public static func target(fromUserInfo userInfo: [AnyHashable: Any]) -> (reminderID: ReminderID, taskID: TaskID)? {
        guard let reminderID = userInfo[UserInfoKey.reminderID] as? String,
            let taskID = userInfo[UserInfoKey.taskID] as? String
        else { return nil }
        return (ReminderID(reminderID), TaskID(taskID))
    }

    /// The occurrence a delivered notification fired for (``occurrence``); `nil` when it
    /// names none (not a repeating task, or posted by a build before issue #235).
    public static func occurrence(fromUserInfo userInfo: [AnyHashable: Any]) -> CalendarDay? {
        (userInfo[UserInfoKey.occurrence] as? String).flatMap { CalendarDay($0) }
    }

    /// ``namesake`` of a delivered notification.
    public static func namesake(fromUserInfo userInfo: [AnyHashable: Any]) -> String? {
        userInfo[ReminderNotificationRequest.UserInfoKey.namesake] as? String
    }
}

/// Shows location notifications. The app implements it with `UNUserNotificationCenter`.
public protocol LocationNotificationPoster: Sendable {
    /// Shows the notification now.
    func post(_ request: LocationNotificationRequest) async
    /// Removes every delivered location notification (another account, sign-out).
    func removeAll() async
}

/// The region monitor: `CLMonitor` in the app, a fake in tests. Identifiers are
/// ``WatchedRegion/identifier``.
public protocol LocationRegionMonitor: Sendable {
    /// The circles watched now.
    func monitoredRegions() async -> [MonitoredRegion]
    /// Watches the circles (an identifier that is watched already gets the new circle).
    func add(_ additions: [LocationRegionPlan.Addition]) async
    /// Stops watching these identifiers.
    func remove(_ identifiers: [String]) async
}

/// The device's position, kept in memory only: never stored, sent or logged.
public protocol LocationPositionSource: Sendable {
    /// The last position the system knows, without asking for a new one; `nil` when none.
    func lastKnownPosition() async -> Coordinate?
    /// Starts or stops the significant-change updates that make the phone pick the
    /// nearest places again when it travels (``LocationReminderCoordinator/positionChanged(_:)``).
    func setFollowsSignificantChanges(_ follows: Bool) async
}
