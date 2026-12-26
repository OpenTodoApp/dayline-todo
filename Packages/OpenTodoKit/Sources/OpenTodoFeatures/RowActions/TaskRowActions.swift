import Foundation
import OpenTodoModel

/// One action of a task row, without opening the task (WP-35, issue #64;
/// docs/design.md "View and edit details", Row actions; docs/ux-concept.md §3.2).
///
/// The iPhone offers them as swipe actions, as the row's context menu and as VoiceOver
/// actions. Every one is one undoable command through the window's ``UndoCoordinator``:
///
/// | Action | Command | Undo toast |
/// |---|---|---|
/// | ``complete`` | ``UndoCoordinator/toggleCompletion(of:playsFeedback:)`` | Completed / Reopened |
/// | ``skip`` | ``UndoCoordinator/skip(_:)`` | Skipped |
/// | ``schedule`` | ``TaskLists/applyWhen(_:time:to:calendar:weekStart:weekend:)`` | Due date changed |
/// | ``move`` | ``TaskLists/move(_:to:)`` | Moved to … |
/// | ``priority`` | ``TaskLists/setPriority(_:_:)`` | Priority set to … |
/// | ``delete`` | ``TaskLists/delete(_:)`` (with its subtree, issue #148) | Deleted: … |
public enum TaskRowAction: String, Hashable, Sendable, CaseIterable, Identifiable {
    /// Completes an open task (reopens a completed one).
    case complete
    /// Skips the current occurrence of a repeating task (issue #221): only offered where
    /// ``applies(to:)``.
    case skip
    /// The When choices (``TaskRowScheduleItem``), or the When sheet.
    case schedule
    /// Moves the task to the top level of a project, or out of every project.
    case move
    /// Priority 1 to 3, or no priority.
    case priority
    /// Deletes the task with its subtree, without confirmation; Undo restores it (issue
    /// #148). Destructive, last in the menu; not offered for a task this client cannot
    /// delete (``TaskItem/canDelete``). Its name is in the `TaskTrees` catalog
    /// (``TaskTreeStrings``).
    case delete

    public var id: String { rawValue }

    /// The leading swipe: a full swipe right completes.
    public static let leadingSwipe: [TaskRowAction] = [.complete]
    /// The trailing swipe, left to right: Schedule (opens the When sheet), Move.
    public static let trailingSwipe: [TaskRowAction] = [.schedule, .move]
    /// The context menu: the swipe actions first, in the same order, then Skip (for a
    /// repeating task), Priority, and Delete, the destructive action, last.
    public static let contextMenu: [TaskRowAction] = leadingSwipe + trailingSwipe + [.skip, .priority, .delete]
    /// The actions VoiceOver needs added: SwiftUI already offers a row's swipe actions
    /// as VoiceOver actions, so only the context menu's others (Skip, Priority, Delete).
    public static let accessibilityActions: [TaskRowAction] = contextMenu.filter {
        !(leadingSwipe + trailingSwipe).contains($0)
    }

    /// The keys of the app's `RowActions` String Catalog (App/iOS/RowActions), which a
    /// Linux test compares with the catalog. The When choices' names come from the
    /// `When` catalog (``WhenChoice/titleKey``), Delete's from the `TaskTrees` catalog
    /// (``TaskTreeStrings/localizationKeys``).
    public static let localizationKeys = [
        "Complete", "Mark as Not Done", undoSkipKey, "Skip", "Schedule", "Move", "Move to Project", "Priority",
        "Pick Date…",
        "No Project", "No Priority", "Priority %lld", "Cancel", doTodayKey,
    ]

    /// The name of ``complete`` on a skipped occurrence record (``TaskItem/isSkippedOccurrence``,
    /// issue #417): the same reopen as Mark as Not Done, named for what it undoes.
    public static let undoSkipKey = "Undo Skip"

    /// **Do Today** on a row of Upcoming's planned part (issue #188): the When choice
    /// Today, offered first in the trailing swipe and after Complete in the context menu.
    /// Not an action of every row, so not a case: a task without a date elsewhere is
    /// scheduled with Schedule › Today.
    public static let doTodayKey = "Do Today"

    /// Whether `task`'s row offers the action: Skip only for a repeating task with a
    /// current occurrence (``TaskItem/canActOnOccurrence``), Delete only for a task this
    /// client can delete (``TaskItem/canDelete``), every other action always.
    public func applies(to task: TaskItem) -> Bool {
        switch self {
        case .skip: task.canActOnOccurrence
        case .delete: task.canDelete
        case .complete, .schedule, .move, .priority: true
        }
    }
}

/// An entry of the context menu's Schedule submenu: the When quick choices, Pick Date…
/// for the When sheet, then No Date (owner decision Q5, docs/ux-concept.md §7).
public enum TaskRowScheduleItem: Hashable, Sendable, Identifiable {
    case choice(WhenChoice)
    /// Opens the When sheet, with its calendar.
    case pickDate

    /// Today, This Evening, Tomorrow, Next Week, Someday, Pick Date…, No Date.
    public static let menu: [TaskRowScheduleItem] = [
        .choice(.today), .choice(.thisEvening), .choice(.tomorrow), .choice(.nextWeek), .choice(.someday),
        .pickDate, .choice(.noDate),
    ]

    public var id: String {
        switch self {
        case let .choice(choice): choice.identifier
        case .pickDate: "pick-date"
        }
    }
}

/// A project to move a task to from its row: No Project first, then every project in
/// the Projects list's order, sub-projects indented.
public struct TaskRowProjectOption: Hashable, Sendable, Identifiable {
    /// The project as it is shown, which is the one a choice of this option is about (``ShownProject``);
    /// `nil` for No Project. A list of options is keyed by it, so that another owner's project gets a row
    /// of its own (issue #81).
    public var target: ShownProject?
    /// `nil` for No Project.
    public var name: String?
    /// Nesting depth (0 for top level and No Project).
    public var depth: Int
    /// The task is there now.
    public var isCurrent: Bool

    public init(target: ShownProject?, name: String?, depth: Int, isCurrent: Bool) {
        self.target = target
        self.name = name
        self.depth = depth
        self.isCurrent = isCurrent
    }

    /// `nil` for No Project.
    public var projectID: ProjectID? { target?.id }

    public var id: String { projectID?.rawValue ?? "no-project" }

    /// The options for a task in `projectID`.
    public static func options(current projectID: ProjectID?, rows: [ProjectRow]) -> [TaskRowProjectOption] {
        options(sharedProject: SharedValue(projectID), rows: rows)
    }

    /// No Project is checked only when every selected task is outside projects.
    public static func options(sharedProject: SharedValue<ProjectID?>?, rows: [ProjectRow]) -> [TaskRowProjectOption] {
        let none = TaskRowProjectOption(
            target: nil, name: nil, depth: 0, isCurrent: sharedProject == SharedValue(nil))
        return [none]
            + rows.map { row in
                TaskRowProjectOption(
                    target: row.shown, name: row.project.name, depth: row.depth,
                    isCurrent: sharedProject?.value == row.id)
            }
    }
}

/// A priority to set from a row: Priority 1 to 3, then No Priority
/// (``TaskItem/defaultPriority``).
public struct TaskRowPriorityOption: Hashable, Sendable, Identifiable {
    public var level: Int
    /// The task has it now.
    public var isCurrent: Bool

    public init(level: Int, isCurrent: Bool) {
        self.level = level
        self.isCurrent = isCurrent
    }

    public var id: Int { level }

    /// `true` for No Priority.
    public var isNone: Bool { level == TaskItem.defaultPriority }

    /// The options for a task with `priority`; a value outside 1...4 counts as none.
    public static func options(current priority: Int) -> [TaskRowPriorityOption] {
        let current = (1...TaskItem.defaultPriority).contains(priority) ? priority : TaskItem.defaultPriority
        return (1...TaskItem.defaultPriority).map { TaskRowPriorityOption(level: $0, isCurrent: $0 == current) }
    }
}

extension TaskLists {
    /// Where `task` can be moved from its row: not to a project the user may only view
    /// (issue #334, ``moveTargets``).
    public func rowProjectOptions(for task: TaskItem) -> [TaskRowProjectOption] {
        TaskRowProjectOption.options(current: task.projectID, rows: moveTargets)
    }

    /// What a Move to Project sheet offers that the user opened with `shown` (``moveTargets(in:)``), for one
    /// task or several.
    /// - Parameter current: The project that every task is in (``BulkSelection/sharedProject``).
    public func moveOptions(
        current: SharedValue<ProjectID?>?, in shown: ShownProjects
    ) -> [TaskRowProjectOption] {
        TaskRowProjectOption.options(sharedProject: current, rows: moveTargets(in: shown))
    }

    /// Completes (or reopens) `task` from its row: the leading swipe or the context
    /// menu. Plays the list's completion haptic (``UndoCoordinator/completionFeedbackCount``)
    /// once the completion is stored, as the row's circle does (issue #36).
    @discardableResult
    public func toggleCompletionFromRow(_ task: TaskItem) async -> Bool {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }

    /// Skips the current occurrence of a repeating task from its row (issue #221): the
    /// series moves to its next date, with Undo. `false` for a task without one, or when
    /// the server did not store it (``UndoCoordinator/failure``).
    @discardableResult
    public func skipFromRow(_ task: TaskItem) async -> Bool {
        await undo.skip(task)
    }
}
