/// The open subtasks of a completed task (issue #136).
///
/// They exist when only the parent was completed: with "Complete subtasks with parent" off, or by
/// another app, the API or an import. As in OpenTodo they leave every list, count and search,
/// their reminders wait, and the completed task shows them (``SubtaskChecklist``; "Open subtasks of
/// tasks completed earlier are kept the same way … Open that task to find them", its help "Keep
/// open subtasks", v1.25.1). That holds whatever the switch says, which only decides what completing
/// a parent does (owner decision, 2026-12-25; it replaced the one on issue #408).
///
/// This is only about what is shown. No task is changed, and once no task above is completed they
/// are back.
package enum KeptSubtasks {
    /// Whether `task` is open with a completed task above it, however far up and in whatever project.
    /// A cycle ends the search.
    /// - Parameter parent: the task with the ID, `nil` when it is missing, deleted or in a deleted
    ///   project. Nobody can open such a task, so what is below it is an orphan that the lists show.
    package static func contains(_ task: TaskItem, parent: (TaskID) throws -> TaskItem?) rethrows -> Bool {
        guard !task.isCompleted, !task.isDeleted else { return false }
        var seen: Set<TaskID> = [task.id]
        var next = task.parentID
        while let id = next, seen.insert(id).inserted {
            guard let above = try parent(id), !above.isDeleted else { return false }
            if above.isCompleted { return true }
            next = above.parentID
        }
        return false
    }
}
