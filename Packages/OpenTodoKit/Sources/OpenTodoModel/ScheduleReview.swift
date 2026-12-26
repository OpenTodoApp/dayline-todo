/// The facts behind a confirmed schedule change. Recheck inside the write, including
/// a retry from the failure banner. Only the due change goes into the sync operations.
/// A fresh inverse built by TaskChanges.inverse has no review attached.
package struct ScheduleReview: Hashable, Codable, Sendable {
    private let title: String
    private let project: ProjectID?
    private let workspace: WorkspaceID?
    private let parent: TaskID?
    private let assignee: UserID?
    private let priority: Int
    private let deadline: CalendarDay?
    private let start: StartValue?
    private let evening: Bool
    private let part: DayPart?
    private let sector: TimeSector?
    private let reminder: Reminder?
    /// The row the change was made on, for one from outside the app or from Plan Today. The other
    /// facts can be the same for a task of another owner that got the ID with a server restore
    /// (issue #81), so the repository checks this one too, wherever it writes the change.
    package let shown: ShownTask?

    package init(_ task: TaskItem, reminder: Reminder? = nil, shown: ShownTask? = nil) {
        title = task.title
        project = task.projectID
        workspace = task.workspaceID
        parent = task.parentID
        assignee = task.assigneeID
        priority = task.priority
        deadline = task.deadline
        start = task.start
        evening = task.evening
        part = task.dayPart
        sector = task.sector
        self.reminder = reminder
        self.shown = shown
    }

    /// Whether the change was made on a row of `task`, and not on a reminder of it in a notification.
    package func isOfRow(_ task: TaskID) -> Bool { reminder == nil && shown?.id == task }

    package struct Changed: Error {
        package init() {}
    }

    package func check(
        task: TaskItem?, due: FieldChange<Due?>?, read: (ReminderID) throws -> Reminder?
    ) throws {
        guard let task, let due, task.due == due.old, !task.isCompleted, !task.isDeleted,
            !task.isRecurring, !task.isOccurrence, self == ScheduleReview(task, reminder: reminder, shown: shown)
        else { throw Changed() }
        if let reminder {
            guard reminder.taskID == task.id, reminder.kind == .relative, !reminder.isDeleted,
                try read(reminder.id) == reminder
            else { throw Changed() }
        }
    }
}

extension Command {
    package func reviewingSchedule(
        of task: TaskItem, reminder: Reminder? = nil, shown: ShownTask? = nil
    ) -> Command? {
        guard case .update(let id, let taskID, var changes) = self, taskID == task.id,
            let due = changes.due, due.old == task.due
        else { return nil }
        changes.scheduleReview = ScheduleReview(task, reminder: reminder, shown: shown)
        return .update(id: id, taskID: taskID, changes: changes)
    }

    /// The row a reviewed schedule change was made on (``ScheduleReview/shown``).
    package var reviewedRow: ShownTask? {
        guard case .update(_, _, let changes) = self else { return nil }
        return changes.scheduleReview?.shown
    }
}
