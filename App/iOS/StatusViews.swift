#if os(iOS)
import OpenTodoDesignSystem
import OpenTodoFeatures
import OpenTodoModel
import SwiftUI

/// The text of an ``UndoAction``, shown in the bottom accessory ("Completed: Buy milk")
/// and as a pushed task detail's subtitle next to Undo.
///
/// The keys are literals, so Xcode keeps them in the catalogs. They are the same keys,
/// tables and placeholders as `UndoActionText(_:)` in OpenTodoFeatures;
/// `UndoActionTextTests` (Linux) checks each one's English and German text.
extension UndoActionText {
    static func text(for action: UndoAction) -> Text {
        // An encrypted title is named "Encrypted title", never by its stored value; an
        // encrypted name "Encrypted project" (or section, label, issue #32).
        switch action.showingTitles({ TaskTitlePresentation.text($0) }).showingNames(StructureText.shownName) {
        case .completed, .reopened: Text(verbatim: announcement(for: action))
        // Issue #410: a repeating task's occurrence, with the next one. Looked up by key
        // (manual entries of the Repeat catalog).
        case .completedOccurrence: Text(verbatim: localized(action))
        case let .skipped(title): Text("Skipped: \(title)")
        case .retitled: Text("Title changed")
        case .notesChanged: Text("Notes changed")
        case .dueChanged: Text("Due date changed")
        case let .moved(projectName?): Text("Moved to \(projectName)")
        case .moved(nil): Text("Removed from project")
        case .reordered: Text("Order changed", tableName: "Ordering")
        case .timeChanged: Text("Time changed", tableName: "Timeline")
        case .durationChanged: Text("Duration changed", tableName: "Timeline")
        case .priorityChanged(TaskItem.defaultPriority): Text("Priority removed")
        case let .priorityChanged(priority): Text("Priority set to \(priority)")
        case let .deleted(title): Text("Deleted: \(title)", tableName: "TaskTrees")
        case let .scheduled(choice): choice.undoText
        // WP-37: in the task detail's own table.
        case .deadlineChanged: Text("Deadline changed", tableName: "TaskDetail")
        case .labelsChanged: Text("Labels changed", tableName: "TaskDetail")
        // Issue #312: the Repeat row.
        case .repeatChanged: Text("Repeat changed", tableName: "Repeat")
        case .repeatStopped: Text("Repeat stopped", tableName: "Repeat")
        // Issue #93: the Where row and the location reminders.
        case .locationChanged: Text("Location changed", tableName: "TaskDetail")
        case .locationRemoved: Text("Location removed", tableName: "TaskDetail")
        case .reminderAdded: Text("Reminder added", tableName: "TaskDetail")
        case .reminderChanged: Text("Reminder changed", tableName: "TaskDetail")
        case .reminderArmedAgain: Text("Reminder armed again", tableName: "TaskDetail")
        case .reminderRemoved: Text("Reminder removed", tableName: "TaskDetail")
        // Issue #159: comments in the task detail.
        case .commentAdded: Text("Comment added", tableName: "TaskDetail")
        case .commentDeleted: Text("Comment deleted", tableName: "TaskDetail")
        case let .subtaskAdded(title): Text("Subtask added: \(title)", tableName: "TaskDetail")
        // Issue #11: the tasks saved from one Ramble note.
        case let .tasksAdded(title): Text("Added: \(title)", tableName: "Ramble")
        // Several tasks at once: the multi-selection (issues #194, #366), and tasks
        // completed one after the other (issue #410).
        case let .completedTasks(count): Text("Completed \(count) tasks", tableName: "Selection")
        case let .reopenedTasks(count): Text("Marked \(count) tasks as not done", tableName: "Selection")
        case let .deletedTasks(count): Text("Deleted \(count) tasks", tableName: "Selection")
        // Managing projects, sections and labels (issue #320).
        case let .structure(change): Text(verbatim: StructureText.undo(change))
        // Archiving projects (issue #418).
        case let .projectArchived(name): Text("Project archived: \(name)", tableName: "Structure")
        case let .projectRestored(name): Text("Project restored: \(name)", tableName: "Structure")
        // Issue #159: the Assignee row.
        case .assigneeChanged: Text("Assignee changed", tableName: "Teams")
        }
    }

}

/// Why this client did not make a change (``WriteFailure/Reason/unsupported(_:)``), for the
/// write-failure banner (``WriteFailureBanner``). The refusals a person can run into from a
/// list or the task detail have their own text; the others share one.
enum UnsupportedWriteText {
    /// - Parameter isUndated: The refused completion was of a repeating task without a date
    ///   (``WriteFailure/RefusedOccurrence/undated``).
    static func text(for write: UnsupportedWrite, isUndated: Bool) -> Text {
        switch write {
        case .seriesDateTaken:
            Text("That date already has an occurrence of this repeating task.")
        case .recurringSeriesWithOpenOccurrences:
            Text("This repeating task still has open occurrences. Change it in the OpenTodo web app.")
        case .recurringCompletion where isUndated:
            Text("This repeating task has no date. Complete it in the OpenTodo web app.")
        case .recurringDueChange:
            Text("Remove the date of this repeating task in the OpenTodo web app.")
        // Issue #159: a viewer's project, and a move across sharing scopes (owner decision Q9).
        case .readOnlyProject:
            Text("You can only view this project, so its tasks can't be changed.", tableName: "Teams")
        default:
            Text("This app can't make this change yet.")
        }
    }
}
#endif
