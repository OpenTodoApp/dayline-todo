import Foundation
import OpenTodoModel

// Reminders as local notifications (issue #156). The owner decided (2026-12-08, #6) to
// deliver reminders the way the official OpenTodo iPhone app does: "They are scheduled on
// the phone from the web app's own data: the next seven days" and "No push service is
// involved" (upstream docs/ios-app.md v1.16.0, "Reminders").
//
// The rules below are upstream's, docs/sync.md v1.16.0, "Reminders":
// - "A `reminder` belongs to one task (`task_id`) and fires at `fire_at`, always a
//   resolved instant." A relative reminder's `fire_at` "is the task's due time plus the
//   offset, a date-only due counting as 09:00 in the computing device's time zone and a
//   zoned due counting as its own instant; with no due date `fire_at` is null and it does
//   not fire." The device that changes the due date writes the new `fire_at` in the same
//   batch, so this device reads `fire_at` and never recomputes it.
// - "A delivery or dismissal **older than `fire_at`** belongs to an earlier firing and does
//   not count, so a snooze or due change racing the server's delivery op still fires
//   again."
// - "A reminder is shown when `fire_at` ≤ now, it is not deleted, not dismissed for the
//   current firing, and its task exists and is neither completed nor deleted."
// docs/reminders.md v1.16.0, "Trash and archived projects": "A reminder does not fire, in
// the app, by push, through a notification channel or as a notification the mobile app
// scheduled, while its task is deleted or while the task's project, or any project above
// it, is in the Trash or archived."
// docs/sync.md "Schema (v1)": `deadline` "fires at 09:00 local on the task's deadline plus
// the offset"; `arrive` and `leave` are "a location reminder, fired by a phone, never a
// `fire_at` or an offset".

/// One reminder that fires within the scheduling window.
public struct DueReminder: Hashable, Sendable {
    public var reminderID: ReminderID
    public var taskID: TaskID
    /// The reminder's `fire_at`.
    public var fireAt: Date
    /// The task's title, or `nil` when it is end-to-end encrypted (``TaskItem/isTitleEncrypted``):
    /// the notification then uses the content-free text.
    public var taskTitle: String?
    /// Whether this client can complete the task (issue #27): not when completing it is a
    /// write it refuses (``TaskItem/unsupportedWrite(for:)``). A repeating task only from a
    /// relative reminder (``ReminderSelection/canComplete(_:from:at:)``). The notification
    /// then has no Complete button.
    public var canComplete: Bool
    /// Whether the notification offers Move to Tomorrow (issue #44, ``ReminderMovePolicy``).
    public var canMoveToTomorrow: Bool
    /// The due time the notification's second line shows (issue #416): the task's due
    /// date, with its time if it has one; for a `deadline` reminder the task's deadline, a
    /// day. `nil` when the task has neither.
    public var due: Due?
    /// The task's project for the second line, or `nil` when its name is end-to-end
    /// encrypted.
    public var project: ReminderNotificationProject?
    /// Whether the user chose the time it fires at (issue #44,
    /// ``ReminderSelection/hasChosenTime(_:of:)``).
    public var hasChosenTime: Bool
    /// ``ReminderSnapshot/namesakes`` of the task.
    public var namesake: String?

    public init(
        reminderID: ReminderID, taskID: TaskID, fireAt: Date, taskTitle: String?, canComplete: Bool = true,
        canMoveToTomorrow: Bool = false, due: Due? = nil, project: ReminderNotificationProject? = nil,
        hasChosenTime: Bool = false, namesake: String? = nil
    ) {
        self.reminderID = reminderID
        self.taskID = taskID
        self.fireAt = fireAt
        self.taskTitle = taskTitle
        self.canComplete = canComplete
        self.canMoveToTomorrow = canMoveToTomorrow
        self.due = due
        self.project = project
        self.hasChosenTime = hasChosenTime
        self.namesake = namesake
    }
}

/// Which reminders the device schedules as local notifications: those that fire within
/// the next seven days, nearest first, at most 64 (issue #156).
public enum ReminderSelection {
    /// "the next seven days" (upstream docs/ios-app.md, "Reminders").
    public static let window: TimeInterval = 7 * 24 * 60 * 60
    /// iOS keeps at most 64 pending local notifications per app; the nearest ones are kept.
    public static let limit = 64

    /// The reminders of `snapshot` that fire after `now` and no later than `now + window`,
    /// ordered by firing time, then reminder ID; at most `limit`.
    ///
    /// A reminder is selected when ``fires(_:task:projects:)`` holds and its `fire_at` is
    /// in `(now, now + window]`. A reminder whose time has passed is not scheduled: how
    /// the official app treats a reminder that arrives after its time is not documented
    /// (unknown, ask upstream).
    /// - Parameter moves: Says which notifications offer Move to Tomorrow, as of the time they
    ///   fire; without it none does.
    public static func select(
        _ snapshot: ReminderSnapshot, now: Date, window: TimeInterval = window, limit: Int = limit,
        moves: ReminderMovePolicy? = nil
    ) -> [DueReminder] {
        let tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let end = now.addingTimeInterval(window)
        var seen: Set<ReminderID> = []
        let due = snapshot.reminders.compactMap { reminder -> DueReminder? in
            guard seen.insert(reminder.id).inserted else { return nil }
            guard let fireAt = reminder.fireAt, fireAt > now, fireAt <= end else { return nil }
            var due = dueReminder(reminder, task: tasks[reminder.taskID], projects: projects, moves: moves)
            due?.namesake = snapshot.namesakes[reminder.taskID]
            return due
        }
        let sorted = due.sorted { a, b in
            a.fireAt != b.fireAt ? a.fireAt < b.fireAt : a.reminderID < b.reminderID
        }
        return Array(sorted.prefix(max(0, limit)))
    }

    /// `reminder` as its notification shows it, whenever it fires; `nil` when it does not
    /// (``fires(_:task:projects:)``).
    /// - Parameter shownAt: When a snoozed notification shows, which its buttons are chosen
    ///   for; `nil` for the reminder's own time.
    static func dueReminder(
        _ reminder: Reminder, task: TaskItem?, projects: [ProjectID: Project], moves: ReminderMovePolicy?,
        shownAt: Date? = nil
    ) -> DueReminder? {
        guard let fireAt = reminder.fireAt, fires(reminder, task: task, projects: projects), let task
        else { return nil }
        let shownAt = shownAt ?? fireAt
        return DueReminder(
            reminderID: reminder.id, taskID: task.id, fireAt: fireAt,
            taskTitle: task.isTitleEncrypted ? nil : task.title,
            canComplete: canComplete(task, from: reminder, at: shownAt),
            canMoveToTomorrow: moves?.movedDue(of: task, from: reminder, at: shownAt) != nil,
            due: shownDue(of: task, for: reminder),
            project: ReminderNotificationProject(task: task, projects: projects),
            hasChosenTime: hasChosenTime(reminder, of: task))
    }

    /// Whether the user chose the time `reminder` fires at (issue #44): a fixed time, or one
    /// relative to a due date with a time. A due date alone and a deadline count as 09:00, an
    /// hour the user never picked.
    static func hasChosenTime(_ reminder: Reminder, of task: TaskItem) -> Bool {
        guard let kind = reminder.kind else { return false }
        switch kind {
        case .absolute: return true
        case .relative: return task.due?.time != nil
        case .deadline, .arrive, .leave, .other: return false
        }
    }

    /// What the notification of `reminder` shows as the due time (issue #416): the task's
    /// due date; a `deadline` reminder is about the deadline, so it shows that day when the
    /// task has one.
    static func shownDue(of task: TaskItem, for reminder: Reminder) -> Due? {
        if reminder.kind == .deadline, let deadline = task.deadline { return .allDay(deadline) }
        return task.due
    }

    /// The next time a candidate enters the window or a full queue frees a slot.
    static func nextBoundary(
        _ snapshot: ReminderSnapshot, now: Date, window: TimeInterval, limit: Int,
        scheduled: [ReminderNotificationRequest]
    ) -> Date? {
        guard limit > 0 else { return nil }
        let tasks = Dictionary(snapshot.tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let projects = Dictionary(snapshot.projects.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Give the notification centre a moment to deliver before freeing its slot. One whose
        // time has come already is left out: it would make this moment the past, over and over.
        var next =
            scheduled.count == limit
            ? scheduled.first(where: { $0.fireAt > now })?.fireAt.addingTimeInterval(1) : nil
        let end = now.addingTimeInterval(window)
        for reminder in snapshot.reminders {
            guard let fireAt = reminder.fireAt, fireAt > end,
                fires(reminder, task: tasks[reminder.taskID], projects: projects)
            else { continue }
            let enters = fireAt.addingTimeInterval(-window)
            next = min(next ?? enters, enters)
        }
        return next
    }

    /// Whether the notification of `reminder` offers Complete. A task that does not repeat:
    /// unless completing it is a write this client refuses. A repeating task completes its
    /// current occurrence through the server (issue #221), and only from a `relative`
    /// reminder: the server moves its `fire_at` with the occurrence, so a notification
    /// whose occurrence is gone no longer matches it (``ReminderResponseHandler``). An
    /// `absolute` or `deadline` reminder stays where it is when the occurrence moves.
    public static func canComplete(_ task: TaskItem, from reminder: Reminder, at fireAt: Date) -> Bool {
        guard task.isRecurring else { return task.unsupportedWrite(for: .complete(task, at: fireAt)) == nil }
        return task.canActOnOccurrence && reminder.kind == .relative
    }

    /// Whether `reminder` fires at its `fire_at`, whenever that is:
    /// - its kind is `relative`, `absolute` or `deadline` (location kinds never have a
    ///   `fire_at`; a reminder without a kind, or of a kind this client does not know, is
    ///   left out: what it means is unknown, ask upstream);
    /// - it has a `fire_at` and is not deleted;
    /// - it is not dismissed for the current firing: a `dismissed_at` counts only when it is
    ///   not older than `fire_at`;
    /// - its task exists, is the reminder's task, and is neither completed nor deleted;
    /// - the task's project and every project above it is known, not in the Trash
    ///   (`projects` holds the projects that are not) and not archived
    ///   (``Project/isArchived``, issue #418). A project this device does not know is
    ///   either in the Trash or not synced yet; it counts as not firing.
    ///
    /// `delivered_at` is not read: the server writes it when it *pushed* the reminder to
    /// other devices, and upstream's rule for showing a reminder does not name it.
    public static func fires(_ reminder: Reminder, task: TaskItem?, projects: [ProjectID: Project]) -> Bool {
        guard let kind = reminder.kind, isTimeKind(kind), let fireAt = reminder.fireAt, !reminder.isDeleted
        else { return false }
        if let dismissedAt = reminder.dismissedAt, dismissedAt >= fireAt { return false }
        guard let task, task.id == reminder.taskID, !task.isCompleted, !task.isDeleted else { return false }
        return isProjectChainShown(task.projectID, projects: projects)
    }

    /// The kinds that fire at their `fire_at`: relative, absolute and deadline.
    public static func isTimeKind(_ kind: ReminderKind) -> Bool {
        switch kind {
        case .relative, .absolute, .deadline: true
        case .arrive, .leave, .other: false
        }
    }

    /// No project, or the project and all its ancestors are among `projects` and none of
    /// them is archived. A cycle in the parents (sync never rejects one) ends the walk.
    static func isProjectChainShown(_ projectID: ProjectID?, projects: [ProjectID: Project]) -> Bool {
        var next = projectID
        var visited: Set<ProjectID> = []
        while let id = next, visited.insert(id).inserted {
            guard let project = projects[id], !project.isArchived else { return false }
            next = project.parentID
        }
        return true
    }
}
