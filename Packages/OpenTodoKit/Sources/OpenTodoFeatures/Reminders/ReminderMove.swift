import Foundation
import OpenTodoModel
import OpenTodoRepository

/// When a reminder notification may offer **Move to Tomorrow** (issue #44), and the due date
/// it would write.
///
/// Unlike a snooze, the move changes the task on every device, so it is offered only where
/// its meaning is clear: an open task that is not part of a series, with a due date of today
/// or earlier, in a project the user may write in, reminded by a `relative` reminder. Such a
/// reminder follows the due date, so the task reminds again. An `absolute` or `deadline`
/// reminder would stay where it is, and a due date after today would move closer.
///
/// The reminder's new time has to be ahead. Before the account's day start, tomorrow is the
/// calendar's today: with 04:00, a task of 01:30 moved at 02:00 would be due half an hour ago
/// and never remind again. The same goes for a reminder set long before the due time.
public struct ReminderMovePolicy: Sendable {
    /// The account's shared and archived projects.
    public var team: Team
    /// The account's day start (``DayStart``): before it, today is still the previous day.
    public var dayStartMinutes: Int
    public var calendar: Calendar

    public init(team: Team = .none, dayStartMinutes: Int = 0, calendar: Calendar) {
        self.team = team
        self.dayStartMinutes = dayStartMinutes
        self.calendar = calendar
    }

    private func planner(at date: Date) -> WhenPlanner {
        WhenPlanner(now: date, calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    /// The due date of `task` moved to the account's tomorrow as of `date`, with its time and
    /// zone kept; `nil` when the notification of `reminder` cannot move it.
    public func movedDue(of task: TaskItem, from reminder: Reminder, at date: Date) -> Due? {
        guard reminder.kind == .relative, !reminder.isDeleted, reminder.taskID == task.id,
            // Without it the write is refused: when it would fire then is unknown.
            let offset = reminder.offsetMinutes,
            !task.isCompleted, !task.isDeleted, !task.isRecurring, !task.isOccurrence,
            team.canWriteTasks(in: task.projectID), let due = task.due,
            // A zone this device does not know: which day it falls on here is unknown.
            !due.isZoned || due.timeZone != nil
        else { return nil }
        let planner = self.planner(at: date)
        guard due.local(in: calendar).date <= planner.today, let command = self.command(for: task, at: date),
            task.unsupportedWrite(for: command) == nil, let moved = planner.due(for: .tomorrow, existing: due),
            // The time the write gives the reminder (``Due/reminderAnchor(in:)``).
            let anchor = moved.reminderAnchor(in: calendar), anchor.addingTimeInterval(Double(offset) * 60) > date
        else { return nil }
        return moved
    }

    /// The When picker's Tomorrow for `task`: the same fields, inverse and undo.
    func command(for task: TaskItem, at date: Date) -> Command? {
        planner(at: date).command(for: task, choice: .tomorrow)
    }
}

/// A move to tomorrow that waits for the user's confirmation in a window (issue #44). It holds
/// what the user is asked about; ``ReminderResponseHandler/confirmMove(_:in:perform:)`` writes
/// only while the task still looks like that.
public struct ReminderMoveReview: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let task: TaskRef
    /// The new due date, with the time and zone the task has.
    public let movedDue: Due
    /// The notification whose button was used.
    let request: ReminderNotificationRequest
    /// The task as stored when the question was asked.
    let stored: TaskItem

    init(task: TaskRef, movedDue: Due, request: ReminderNotificationRequest, stored: TaskItem) {
        id = UUID()
        self.task = task
        self.movedDue = movedDue
        self.request = request
        self.stored = stored
    }

    /// The task's title for the question inside the app; `nil` when it is encrypted.
    public var title: String? { stored.isTitleEncrypted ? nil : stored.title }

    /// The new due date as the user reads it: the weekday, day and month, and the time if the
    /// task has one.
    public func dueText(calendar: Calendar, locale: Locale) -> String {
        let local = movedDue.local(in: calendar)
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).day().month(.wide)
        if let time = local.time, let instant = local.date.instant(at: time, in: calendar) {
            return instant.formatted(style.hour().minute())
        }
        return local.date.instant(in: calendar)?.formatted(style) ?? local.date.description
    }

    /// Whether the task still is what the user was asked about.
    func matches(_ task: TaskItem, movedDue: Due) -> Bool {
        task.due == stored.due && task.title == stored.title && task.projectID == stored.projectID
            && movedDue == self.movedDue
    }
}

/// What confirming a ``ReminderMoveReview`` did.
public enum ReminderMoveOutcome: Hashable, Sendable {
    /// The task is due tomorrow; the window offers Undo.
    case moved
    /// The task, its reminder, the account or the day changed since the question: nothing was
    /// written.
    case changed
    /// The write was refused or could not be stored; the window's failure banner says why.
    case notStored
    /// Answered already (a second tap, or the same question in another window).
    case alreadyAnswered
}
