import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// One local notification for a reminder, as the app hands it to the system (issue #156).
///
/// The identifier names the account, the reminder and its firing time, so a reminder whose
/// `fire_at` moves (a snooze, a due change) becomes a new notification and the old one is
/// removed, and equal IDs in two accounts stay apart (issue #60).
/// The user info also names the account it belongs to and its category (its buttons,
/// issue #27): a tap or a button acts only on the account that scheduled it
/// (``ReminderResponseHandler``).
public struct ReminderNotificationRequest: Hashable, Sendable {
    /// Every identifier this client uses starts with it, so other notifications are never
    /// touched.
    public static let identifierPrefix = "opentodo.reminder."

    public var reminderID: ReminderID
    public var taskID: TaskID
    /// When the notification fires: the reminder's `fire_at`.
    public var fireAt: Date
    /// The task's title, or `nil` for the discreet text ("OpenTodo reminder"): titles are
    /// off (the default), or the title is end-to-end encrypted.
    public var title: String?
    /// The account that scheduled the notification; `nil` only for notifications of a build
    /// before issue #27, which no button or tap acts on.
    public var accountID: AccountID?
    /// The buttons: Complete and Open, or only Open when this client cannot complete the
    /// task (``DueReminder/canComplete``).
    public var category: ReminderNotificationCategory
    /// What the second line shows as the due time (issue #416): the task's due date, with
    /// its time if it has one. `nil` when the task has none; the line then shows `fireAt`.
    public var due: Due?
    /// The project the second line names, or `nil` when it names none: titles are off, or
    /// the project's name is end-to-end encrypted.
    public var project: ReminderNotificationProject?
    /// Whether it may break through a Focus (issue #44): the user turned Time Sensitive on and
    /// chose the time it fires at (``DueReminder/hasChosenTime``). For a snooze see
    /// ``SnoozedReminderRequest/isTimeSensitive``.
    public var isTimeSensitive: Bool
    /// ``DueReminder/namesake``: which task Complete is about where another one had its ID (issue
    /// #81). `nil` for almost every task, and in a notification from before a restore.
    public var namesake: String?

    public init(
        reminderID: ReminderID, taskID: TaskID, fireAt: Date, title: String?, accountID: AccountID? = nil,
        category: ReminderNotificationCategory = .reminder, due: Due? = nil,
        project: ReminderNotificationProject? = nil, isTimeSensitive: Bool = false, namesake: String? = nil
    ) {
        self.reminderID = reminderID
        self.taskID = taskID
        self.fireAt = fireAt
        self.title = title
        self.accountID = accountID
        self.category = category
        self.due = due
        self.project = project
        self.isTimeSensitive = isTimeSensitive
        self.namesake = namesake
    }

    /// The task the notification is about.
    var shown: ShownTask { ShownTask(taskID, namesake: namesake) }

    /// The request for `reminder` of `account`, with its title and its project only when
    /// `showsTitles` is on, and Time Sensitive only when `allowsTimeSensitive` is on.
    public init(
        _ reminder: DueReminder, showsTitles: Bool, account: AccountID? = nil, allowsTimeSensitive: Bool = false
    ) {
        self.init(
            reminderID: reminder.reminderID, taskID: reminder.taskID, fireAt: reminder.fireAt,
            title: showsTitles ? reminder.taskTitle : nil, accountID: account,
            category: ReminderNotificationCategory(
                canComplete: reminder.canComplete, canMoveToTomorrow: reminder.canMoveToTomorrow),
            due: reminder.due,
            project: showsTitles ? reminder.project : nil,
            isTimeSensitive: allowsTimeSensitive && reminder.hasChosenTime, namesake: reminder.namesake)
    }

    /// ``localIdentifier`` with the account (``AccountNotificationIdentifier``, issue #60):
    /// `opentodo.reminder.a1/<account>.<reminder id>.<fire_at in Unix ms>`.
    public var identifier: String {
        AccountNotificationIdentifier.owned(localIdentifier, prefix: Self.identifierPrefix, by: accountID)
    }

    /// `opentodo.reminder.<reminder id>.<fire_at in Unix ms>`: names the reminder within its
    /// account. The notifications bell keeps it (``NotificationInboxLog``), and up to Dayline
    /// 1.0 it was the notification's identifier, so it must not change. Reminder IDs never
    /// contain a character that needs escaping here (1 to 64 of letters, digits and
    /// `. _ : @ + = ~ -`).
    public var localIdentifier: String {
        "\(Self.identifierPrefix)\(reminderID.rawValue).\(fireAtMilliseconds)"
    }

    /// Whether `identifier` is this notification's or that of its snooze, as this build or an
    /// earlier one writes them. If not, one of the two is damaged or names another account, and
    /// nothing may act on it (issue #60).
    public func isIdentified(by identifier: String) -> Bool {
        let snooze = SnoozedReminderRequest(reminder: self, fireAt: fireAt)
        return [self.identifier, localIdentifier, snooze.identifier, snooze.localIdentifier].contains(identifier)
    }

    /// `fire_at` in Unix milliseconds, the server's precision.
    public var fireAtMilliseconds: Int64 {
        Int64((fireAt.timeIntervalSince1970 * 1_000).rounded())
    }

    /// Whether `identifier` is one of this client's reminder notifications.
    public static func isReminderIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    // MARK: - User info

    /// The keys of ``userInfo``; the system keeps them with the notification.
    public enum UserInfoKey {
        public static let reminderID = "opentodo.reminderID"
        public static let taskID = "opentodo.taskID"
        public static let fireAt = "opentodo.fireAt"
        public static let title = "opentodo.title"
        public static let accountID = "opentodo.accountID"
        public static let category = "opentodo.category"
        /// The due date of the second line, `YYYY-MM-DD` (issue #416).
        public static let dueDate = "opentodo.dueDate"
        /// Its time, `HH:MM`; absent for a date alone.
        public static let dueTime = "opentodo.dueTime"
        /// The time's IANA zone; absent for a floating time.
        public static let dueZone = "opentodo.dueZone"
        /// `inbox` or `named`; absent when the second line names no project.
        public static let project = "opentodo.project"
        /// The project's name, with `named`.
        public static let projectName = "opentodo.projectName"
        /// `1` for a Time Sensitive reminder (issue #44); absent for any other.
        public static let timeSensitive = "opentodo.timeSensitive"
        /// `WatchReminderResponse.namesakeKey` on the Watch.
        public static let namesake = "opentodo.namesake"
    }

    /// What the notification carries, so a pending one can be compared with the wanted
    /// one and opening it can show the task. Strings and numbers only (property-list
    /// values).
    public var userInfo: [String: String] {
        var info = [
            UserInfoKey.reminderID: reminderID.rawValue,
            UserInfoKey.taskID: taskID.rawValue,
            UserInfoKey.fireAt: String(fireAtMilliseconds),
            UserInfoKey.category: category.rawValue,
        ]
        if let title { info[UserInfoKey.title] = title }
        if let accountID { info[UserInfoKey.accountID] = accountID.rawValue }
        if let due {
            info[UserInfoKey.dueDate] = due.date.description
            if let time = due.time { info[UserInfoKey.dueTime] = time.description }
            if let zone = due.timeZoneIdentifier { info[UserInfoKey.dueZone] = zone }
        }
        switch project {
        case nil: break
        case .inbox?: info[UserInfoKey.project] = "inbox"
        case .named(let name)?:
            info[UserInfoKey.project] = "named"
            info[UserInfoKey.projectName] = name
        }
        if isTimeSensitive { info[UserInfoKey.timeSensitive] = "1" }
        if let namesake { info[UserInfoKey.namesake] = namesake }
        return info
    }

    /// The request a pending notification was made from, or `nil` when its user info is
    /// not this client's.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let reminderID = userInfo[UserInfoKey.reminderID] as? String,
            let taskID = userInfo[UserInfoKey.taskID] as? String,
            let fireAt = (userInfo[UserInfoKey.fireAt] as? String).flatMap(Int64.init)
        else { return nil }
        // A notification of a build before issue #27 has neither an account nor a
        // category: it reads as the default category without an account, so the next
        // reschedule replaces it with one that has both. One of a build before issue
        // #416 has no due date and no project, and is replaced the same way.
        let due = (userInfo[UserInfoKey.dueDate] as? String).flatMap(CalendarDay.init).map { day in
            Due(
                date: day, time: (userInfo[UserInfoKey.dueTime] as? String).flatMap(WallTime.init),
                timeZoneIdentifier: userInfo[UserInfoKey.dueZone] as? String)
        }
        var project: ReminderNotificationProject?
        switch userInfo[UserInfoKey.project] as? String {
        case "inbox": project = .inbox
        case "named": project = (userInfo[UserInfoKey.projectName] as? String).map { .named($0) }
        default: project = nil
        }
        self.init(
            reminderID: ReminderID(reminderID), taskID: TaskID(taskID),
            fireAt: Date(timeIntervalSince1970: Double(fireAt) / 1_000),
            title: userInfo[UserInfoKey.title] as? String,
            accountID: (userInfo[UserInfoKey.accountID] as? String).map { AccountID(rawValue: $0) },
            category: (userInfo[UserInfoKey.category] as? String).flatMap(ReminderNotificationCategory.init(rawValue:))
                ?? .reminder,
            due: due, project: project,
            isTimeSensitive: userInfo[UserInfoKey.timeSensitive] as? String == "1",
            namesake: userInfo[UserInfoKey.namesake] as? String)
    }

    // MARK: - Without content

    /// The same reminder with nothing of the task in it (issue #81): the system stores the
    /// title, the project and the due date with the notification. The second line then shows
    /// the reminder's own time (``ReminderNotificationBody``).
    public func withoutContent() -> ReminderNotificationRequest {
        var request = self
        request.title = nil
        request.project = nil
        request.due = nil
        return request
    }

    /// Whether this is a notification of `account` that holds nothing of the task.
    public func isContentFree(of account: AccountID) -> Bool {
        accountID == account && self == withoutContent()
    }

    /// Older notifications without an owner must never match by task ID alone.
    public var taskRef: TaskRef? {
        accountID.map { TaskRef(taskID, owner: .account($0)) }
    }

    /// The task a notification's user info names, for opening it.
    public static func taskID(fromUserInfo userInfo: [AnyHashable: Any]) -> TaskID? {
        (userInfo[UserInfoKey.taskID] as? String).map { TaskID($0) }
    }
}

/// A notification of this client that the system holds: its identifier, and the request
/// it was made from when that can still be read.
public struct PendingReminderNotification: Hashable, Sendable {
    public var identifier: String
    public var request: ReminderNotificationRequest?

    public init(identifier: String, request: ReminderNotificationRequest?) {
        self.identifier = identifier
        self.request = request
    }

    public init(_ request: ReminderNotificationRequest) {
        self.init(identifier: request.identifier, request: request)
    }
}

/// Whether the user allows this app's notifications.
public enum ReminderAuthorization: Hashable, Sendable {
    /// Never asked.
    case notDetermined
    /// Refused (in the system's question or later in the system Settings).
    case denied
    /// Allowed (also provisionally or for a limited time).
    case authorized
}

/// The system's notification centre, as the reminder scheduler needs it. The app
/// implements it with `UNUserNotificationCenter`; tests use a fake.
public protocol ReminderNotificationCenter: Sendable {
    /// Gives an earlier build's pending reminders and snoozes the identifiers that name their
    /// account, with the content and time they have (``EarlierReminderAdoption``, issue #60).
    /// ``ReminderCoordinator`` asks for it before anything else. `false` when some are left:
    /// it then asks again before its next change.
    func adoptEarlierReminders() async -> Bool
    /// This client's pending reminder notifications (identifiers with
    /// ``ReminderNotificationRequest/identifierPrefix``).
    func pendingReminders() async -> [PendingReminderNotification]
    /// Both kinds of pending notification, from the same queue read when available.
    func pendingReminderSchedule() async -> (
        reminders: [PendingReminderNotification], snoozes: [SnoozedReminderRequest]
    )
    /// Adds the notifications; one with the identifier of a pending one replaces it.
    func add(_ requests: [ReminderNotificationRequest]) async
    /// Removes the pending notifications with these identifiers.
    func removePending(_ identifiers: [String]) async
    /// Removes every pending and delivered reminder notification of this client, snoozed
    /// ones (issue #336) included.
    func removeAllReminders() async
    /// The same, but those made from a request that `stays` accepts are left alone, pending and
    /// delivered (issue #81). One that cannot be read goes.
    func removeReminders(unless stays: @Sendable (ReminderNotificationRequest) -> Bool) async
    /// Removes the delivered reminder notifications of `task`, snoozed ones included (it
    /// was completed from one of them, issue #27).
    func removeDelivered(of task: TaskRef) async
    /// The delivered notifications of every kind that name a task and its account, to find those
    /// about tasks that a server restore took out of sight (issue #81).
    func deliveredTaskNotifications() async -> [DeliveredTaskNotification]
    /// Removes the delivered notifications with these identifiers, and nothing else.
    func removeDelivered(_ identifiers: [String]) async
    /// This client's pending snoozed notifications (identifiers with
    /// ``SnoozedReminderRequest/identifierPrefix``, issue #336); one whose user info cannot
    /// be read is left out.
    func pendingSnoozes() async -> [SnoozedReminderRequest]
    /// Adds a snoozed notification, at its ``SnoozedReminderRequest/fireAt``; it replaces a
    /// pending one with the same identifier.
    func addSnooze(_ request: SnoozedReminderRequest) async
    /// The current permission.
    func authorization() async -> ReminderAuthorization
    /// Whether the user turned Time Sensitive notifications off for this app in the system
    /// Settings (issue #44).
    func isTimeSensitiveTurnedOff() async -> Bool
    /// Asks the user for permission (alerts and sounds, and the app icon's badge, issue
    /// #308); `true` when allowed.
    func requestAuthorization() async -> Bool
}

extension ReminderNotificationCenter {
    /// A centre that holds nothing of an earlier build has nothing to move.
    public func adoptEarlierReminders() async -> Bool { true }

    public func pendingReminderSchedule() async -> (
        reminders: [PendingReminderNotification], snoozes: [SnoozedReminderRequest]
    ) {
        (await pendingReminders(), await pendingSnoozes())
    }

    /// Without its own way to tell them apart, a centre keeps none.
    public func removeReminders(unless stays: @Sendable (ReminderNotificationRequest) -> Bool) async {
        await removeAllReminders()
    }

    /// A centre that cannot say what it shows has nothing to remove one by one.
    public func deliveredTaskNotifications() async -> [DeliveredTaskNotification] { [] }
    public func removeDelivered(_ identifiers: [String]) async {}
}

/// What turns the pending notifications into the wanted ones.
public struct ReminderSchedulePlan: Hashable, Sendable {
    /// Pending notifications to remove: no longer wanted, or not readable.
    public var remove: [String]
    /// Notifications to add: new ones, and wanted ones whose text changed (added under the
    /// same identifier, which replaces the pending one).
    public var add: [ReminderNotificationRequest]

    public init(remove: [String] = [], add: [ReminderNotificationRequest] = []) {
        self.remove = remove
        self.add = add
    }

    public var isEmpty: Bool { remove.isEmpty && add.isEmpty }

    /// The changes from `pending` to `wanted`. Nothing is removed and added again when it
    /// is already pending as wanted, so unchanged notifications are left alone.
    public static func diff(
        pending: [PendingReminderNotification], wanted: [ReminderNotificationRequest]
    ) -> ReminderSchedulePlan {
        let wantedByID = Dictionary(wanted.map { ($0.identifier, $0) }, uniquingKeysWith: { first, _ in first })
        var pendingByID: [String: ReminderNotificationRequest] = [:]
        var remove: [String] = []
        for notification in pending {
            if let request = notification.request, wantedByID[notification.identifier] != nil {
                pendingByID[notification.identifier] = request
            } else {
                remove.append(notification.identifier)
            }
        }
        var seen: Set<String> = []
        let add = wanted.filter { request in
            seen.insert(request.identifier).inserted && pendingByID[request.identifier] != request
        }
        return ReminderSchedulePlan(remove: remove.sorted(), add: add)
    }
}
