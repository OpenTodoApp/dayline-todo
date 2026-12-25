import Foundation
import OpenTodoCredentials
import OpenTodoModel

/// A snooze button of a reminder notification (issue #336): **Snooze 10 Min**, **Snooze 1
/// Hour** and **Tomorrow Morning**, upstream's three choices ("10 minutes, 1 hour,
/// tomorrow at 09:00", upstream openspec/specs/reminders/spec.md v1.15.0, "Snooze and
/// dismiss"; `snoozeUntil` in web/src/lib/reminderTime.ts).
///
/// Unlike upstream's snooze, which writes the reminder's `fire_at`, a snooze here only
/// schedules the notification again on this device (owner decision 2026-12-11 for v1;
/// writing the reminder is a follow-up): nothing is written, so the task and its reminders
/// stay as they are on every device. Opening or completing the task removes the snoozed
/// notification (``ReminderResponseHandler``), and so does a change after which its reminder
/// no longer fires at the time it was snoozed from (``SnoozeCheck``).
public enum ReminderSnoozeChoice: String, CaseIterable, Hashable, Sendable, Codable {
    case tenMinutes
    case oneHour
    case tomorrowMorning

    /// The time of day Tomorrow Morning fires at: 09:00, upstream's default reminder time.
    /// The account has no morning time this client knows (its `user_prefs` hold a day start
    /// and day parts, but no time for a morning).
    public static let morning = (hour: 9, minute: 0)

    /// When the snoozed notification fires, seen from `now`: ten minutes or an hour later,
    /// or 09:00 on the next calendar day in `calendar` (its time zone).
    public func fireDate(after now: Date, calendar: Calendar) -> Date {
        switch self {
        case .tenMinutes:
            return now.addingTimeInterval(10 * 60)
        case .oneHour:
            return now.addingTimeInterval(60 * 60)
        case .tomorrowMorning:
            let today = calendar.startOfDay(for: now)
            guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: today),
                let morning = calendar.date(
                    bySettingHour: Self.morning.hour, minute: Self.morning.minute, second: 0, of: tomorrow)
            else { return now.addingTimeInterval(24 * 60 * 60) }
            return morning
        }
    }

    /// Whether the user picked an exact time: in ten minutes or in an hour, but not at some point
    /// tomorrow morning (issue #44).
    public var isExact: Bool {
        switch self {
        case .tenMinutes, .oneHour: true
        case .tomorrowMorning: false
        }
    }

    /// The notification button that snoozes this way.
    public var action: ReminderNotificationAction {
        switch self {
        case .tenMinutes: .snoozeTenMinutes
        case .oneHour: .snoozeOneHour
        case .tomorrowMorning: .snoozeTomorrowMorning
        }
    }
}

/// A reminder notification shown again later on this device (issue #336): the notification
/// the user snoozed, with its title, task, account and buttons, at a new time.
///
/// Its identifier, `opentodo.snooze.a1/<account>.<reminder id>`, is outside the reminders' own
/// prefix (``ReminderNotificationRequest/identifierPrefix``), so the scheduler's reschedules
/// never take it away; one per reminder of an account, so snoozing it again replaces it, and
/// never the snooze of an equal ID in another account (issue #60). Its user info is the
/// reminder notification's, the reminder's own `fire_at` included (so Complete on a
/// repeating task still checks the occurrence it was about, issue #221), plus the time it
/// was snoozed to and the button that did it.
public struct SnoozedReminderRequest: Hashable, Sendable {
    /// Every snoozed notification's identifier starts with it.
    public static let identifierPrefix = "opentodo.snooze."
    /// The user-info key of ``fireAt`` (Unix milliseconds).
    public static let snoozedUntilKey = "opentodo.snoozedUntil"
    /// The user-info key of ``choice``.
    public static let choiceKey = "opentodo.snoozeChoice"

    /// The notification that was snoozed, as it was scheduled.
    public var reminder: ReminderNotificationRequest
    /// When it fires again.
    public var fireAt: Date
    /// The button that snoozed it; `nil` for a snooze of a build before issue #44.
    public var choice: ReminderSnoozeChoice?

    public init(reminder: ReminderNotificationRequest, fireAt: Date, choice: ReminderSnoozeChoice? = nil) {
        self.reminder = reminder
        self.fireAt = fireAt
        self.choice = choice
    }

    /// Whether the snoozed notification may break through a Focus (issue #44): its reminder may,
    /// and the user picked an exact time for the snooze. Tomorrow Morning puts the task off
    /// without one, and without a known button nothing says that there was one.
    public var isTimeSensitive: Bool { reminder.isTimeSensitive && choice?.isExact == true }

    /// ``localIdentifier`` with the account (``AccountNotificationIdentifier``, issue #60):
    /// `opentodo.snooze.a1/<account>.<reminder id>`.
    public var identifier: String {
        AccountNotificationIdentifier.owned(
            localIdentifier, prefix: Self.identifierPrefix, by: reminder.accountID)
    }

    /// `opentodo.snooze.<reminder id>`: the snooze's identifier up to Dayline 1.0.
    public var localIdentifier: String { Self.identifierPrefix + reminder.reminderID.rawValue }

    public var taskID: TaskID { reminder.taskID }

    /// Whether `identifier` is one of this client's snoozed notifications.
    public static func isSnoozeIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix(identifierPrefix)
    }

    /// The reminder notification's user info and the time it was snoozed to.
    public var userInfo: [String: String] {
        var info = reminder.userInfo
        info[Self.snoozedUntilKey] = String(Int64((fireAt.timeIntervalSince1970 * 1_000).rounded()))
        if let choice { info[Self.choiceKey] = choice.rawValue }
        return info
    }

    /// The request a pending snoozed notification was made from, or `nil` when its user info
    /// is not this client's.
    public init?(userInfo: [AnyHashable: Any]) {
        guard let reminder = ReminderNotificationRequest(userInfo: userInfo),
            let until = (userInfo[Self.snoozedUntilKey] as? String).flatMap(Int64.init)
        else { return nil }
        self.init(
            reminder: reminder, fireAt: Date(timeIntervalSince1970: Double(until) / 1_000),
            choice: (userInfo[Self.choiceKey] as? String).flatMap(ReminderSnoozeChoice.init(rawValue:)))
    }
}

extension SnoozedReminderRequest {
    /// The same snooze of the changed reminder notification.
    func with(_ change: (ReminderNotificationRequest) -> ReminderNotificationRequest) -> SnoozedReminderRequest {
        var changed = self
        changed.reminder = change(reminder)
        return changed
    }
}

/// What an account's data says about its snoozed notifications: one rule for a snooze that is
/// pending and for one that waited while its account was closed (issues #44 and #60).
///
/// A snooze repeats one firing of one reminder. It is still right while that reminder belongs to
/// the same task and fires at the same time (``ReminderSelection/fires(_:task:projects:)``). A
/// completed task, a dismissed or deleted reminder, another due date and an occurrence that is
/// over end it; otherwise it would remind next to the reminder's new firing, or of nothing.
struct SnoozeCheck {
    private let account: AccountID?
    private let showsTitles: Bool
    private let allowsTimeSensitive: Bool
    private let moves: ReminderMovePolicy?
    private let reminders: [ReminderID: Reminder]
    private let tasks: [TaskID: TaskItem]
    private let projects: [ProjectID: Project]
    private let namesakes: [TaskID: String]

    init(
        _ snapshot: ReminderSnapshot, account: AccountID?, showsTitles: Bool, allowsTimeSensitive: Bool,
        moves: ReminderMovePolicy?
    ) {
        self.account = account
        self.showsTitles = showsTitles
        self.allowsTimeSensitive = allowsTimeSensitive
        self.moves = moves
        reminders = Dictionary(snapshot.reminders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        namesakes = snapshot.namesakes
    }

    /// Whether the data has the reminder at all. The snapshot leaves out reminders that do not
    /// fire, and also those of a task that cannot be read.
    func knows(_ id: ReminderID) -> Bool { reminders[id] != nil }

    /// The snooze until `until` of the firing at `remindedAt` (Unix milliseconds), with the
    /// title, project, due date and buttons as they are now; `nil` when it is over. The buttons
    /// are those of the moment it shows: a task due tomorrow can move once tomorrow has come.
    /// Whether it is Time Sensitive also follows the setting and the reminder as they are now.
    func snooze(
        of reminderID: ReminderID, taskID: TaskID, remindedAt: Int64, until: Date, choice: ReminderSnoozeChoice?
    ) -> SnoozedReminderRequest? {
        guard let reminder = reminders[reminderID], reminder.taskID == taskID,
            var due = ReminderSelection.dueReminder(
                reminder, task: tasks[taskID], projects: projects, moves: moves, shownAt: until)
        else { return nil }
        due.namesake = namesakes[taskID]
        let request = ReminderNotificationRequest(
            due, showsTitles: showsTitles, account: account, allowsTimeSensitive: allowsTimeSensitive)
        guard request.fireAtMilliseconds == remindedAt else { return nil }
        return SnoozedReminderRequest(reminder: request, fireAt: until, choice: choice)
    }

    /// `snooze` as the data has it now; `nil` when it is over or the data does not have it.
    func current(_ snooze: SnoozedReminderRequest) -> SnoozedReminderRequest? {
        self.snooze(
            of: snooze.reminder.reminderID, taskID: snooze.taskID, remindedAt: snooze.reminder.fireAtMilliseconds,
            until: snooze.fireAt, choice: snooze.choice)
    }
}
