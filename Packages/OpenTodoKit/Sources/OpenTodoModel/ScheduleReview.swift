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

    package init(_ task: TaskItem, reminder: Reminder? = nil) {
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
    }

    package struct Changed: Error {
        package init() {}
    }

    package func check(
        task: TaskItem?, due: FieldChange<Due?>?, read: (ReminderID) throws -> Reminder?
    ) throws {
        guard let task, let due, task.due == due.old, !task.isCompleted, !task.isDeleted,
            !task.isRecurring, !task.isOccurrence, self == ScheduleReview(task, reminder: reminder)
        else { throw Changed() }
        if let reminder {
            guard reminder.taskID == task.id, reminder.kind == .relative, !reminder.isDeleted,
                try read(reminder.id) == reminder
            else { throw Changed() }
        }
    }
}

extension Command {
    package func reviewingSchedule(of task: TaskItem, reminder: Reminder? = nil) -> Command? {
        guard case .update(let id, let taskID, var changes) = self, taskID == task.id,
            let due = changes.due, due.old == task.due
        else { return nil }
        changes.scheduleReview = ScheduleReview(task, reminder: reminder)
        return .update(id: id, taskID: taskID, changes: changes)
    }
}
