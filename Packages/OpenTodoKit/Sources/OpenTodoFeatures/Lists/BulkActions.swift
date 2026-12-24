import Foundation
import OpenTodoModel
import OpenTodoRepository

/// What a bulk action can do with the Mac's multi-selection (issue #194).
public enum BulkCommand: Hashable, Sendable, CaseIterable {
    /// Task › Complete (⌘↩, Space): the open tasks, each with its open subtasks.
    case complete
    /// Task › Mark as Not Done: offered when every selected task is completed.
    case reopen
    /// Task › When… (⌘S) and Schedule: the When choices for the open tasks.
    case when
    /// Task › Move to Project… (⇧⌘M) and the context menu's Move to Project.
    case move
    /// Task › Priority (⌥⌘1–⌥⌘4).
    case priority
    /// Task › Delete (⌘⌫): every task this client can delete, each with its subtree.
    case delete
}

/// The tasks a list has selected for the Mac's and iPhone's bulk actions.
///
/// Only the rows the list shows count: an ID the list no longer shows (a task that
/// another window completed) is left out, so the actions and the inspector's "3 Tasks
/// Selected" never count a task the user can't see.
public struct BulkSelection: Hashable, Sendable {
    /// The selected tasks in display order, each once.
    public let tasks: [TaskItem]

    /// - Parameters:
    ///   - ids: The list's selection.
    ///   - rows: The rows the list shows, in display order (a task can be listed twice, as
    ///     in Today and This Evening; it is taken once).
    public init(_ ids: Set<TaskID>, in rows: [TaskItem]) {
        // The menu and inspector ask even when the user has just switched lists.
        // For a single ID, only its first occurrence belongs to the selection.
        guard !ids.isEmpty else {
            tasks = []
            return
        }
        if ids.count == 1, let id = ids.first {
            tasks = rows.first { $0.id == id }.map { [$0] } ?? []
            return
        }
        var seen: Set<TaskID> = []
        tasks = rows.filter { ids.contains($0.id) && seen.insert($0.id).inserted }
    }

    public var count: Int { tasks.count }

    /// A selection containing any viewer-only task has no write actions.
    public func isWritable(in team: Team) -> Bool {
        !tasks.isEmpty && !tasks.contains(where: team.isReadOnly)
    }

    /// The tasks the menu bar's commands act on: the selection, or `nil` when there is
    /// none, a task in it may only be viewed, or the list is covered.
    ///
    /// A menu shortcut reaches the window whatever is in front of the list. Under Quick Add
    /// or a sheet nobody sees the selection, so ⌘↩, ⌥⌘1–⌥⌘4, ⇧⌘M and ⌘S must not change it.
    /// - Parameter isCovered: Quick Add, a sheet or a dialog is in front of the list.
    public func menuTasks(in team: Team, isCovered: Bool) -> [TaskItem]? {
        !isCovered && isWritable(in: team) ? tasks : nil
    }

    /// `true` for two or more tasks: the bulk actions apply. One task keeps the
    /// single-task commands (Skip, Edit Title, Pick Date…).
    public var isMultiple: Bool { tasks.count > 1 }

    /// The selected tasks that are open, the targets of Complete and When.
    public var openTasks: [TaskItem] { tasks.filter { !$0.isCompleted && !$0.isDeleted } }

    /// Every selected task is completed (the Completed list, a project's completed rows):
    /// Complete becomes Mark as Not Done.
    public var isAllCompleted: Bool { !tasks.isEmpty && tasks.allSatisfy(\.isCompleted) }

    /// Every selected task is a skipped occurrence record (Search, issue #417): Mark as
    /// Not Done becomes Undo Skip. The write is the same reopen.
    public var isAllSkipped: Bool { !tasks.isEmpty && tasks.allSatisfy(\.isSkippedOccurrence) }

    /// The project every selected task is in, for the check mark in Move to Project;
    /// `nil` when they are in different projects (no check mark at all).
    public var sharedProject: SharedValue<ProjectID?>? {
        guard let first = tasks.first, tasks.allSatisfy({ $0.projectID == first.projectID }) else { return nil }
        return SharedValue(first.projectID)
    }

    /// The priority every selected task has, for the check mark in Priority; `nil` when
    /// they differ.
    public var sharedPriority: Int? {
        guard let first = tasks.first, tasks.allSatisfy({ $0.priority == first.priority }) else { return nil }
        return first.priority
    }

    /// The bulk commands this selection offers; empty without a selection.
    public var commands: Set<BulkCommand> {
        guard !tasks.isEmpty else { return [] }
        var commands: Set<BulkCommand> = [.move, .priority]
        if !openTasks.isEmpty {
            commands.insert(.complete)
            commands.insert(.when)
        } else if isAllCompleted, tasks.contains(where: Self.canReopen) {
            commands.insert(.reopen)
        }
        if tasks.contains(where: \.canDelete) { commands.insert(.delete) }
        return commands
    }
}

extension BulkSelection {
    /// The task can be marked as not done here, its project aside (``isWritable(in:)``).
    static func canReopen(_ task: TaskItem) -> Bool {
        ReopenDecision(for: task, in: .none).isAllowed
    }
}

/// A value all selected tasks share (``BulkSelection/sharedProject``), so that "no project"
/// (`nil` inside) can be told from "different projects" (no value).
public struct SharedValue<Value: Hashable & Sendable>: Hashable, Sendable {
    public let value: Value

    public init(_ value: Value) {
        self.value = value
    }
}

/// What a bulk action did to the selected tasks (issue #194). Subtasks that a selected
/// task's cascade writes are not counted: they follow their task.
public struct BulkOutcome: Hashable, Sendable {
    /// Selected tasks whose change was stored, all of them in one undo step.
    public var changed = 0
    /// Selected tasks the action leaves as they are: already that way (a completed task
    /// for Complete), or already written by a selected parent's cascade.
    public var unchanged = 0
    /// Selected tasks whose change was not stored. The failure banner says why, once
    /// for all of them, with one Retry for those that can be retried
    /// (``UndoCoordinator/failure``).
    public var failed = 0

    public init(changed: Int = 0, unchanged: Int = 0, failed: Int = 0) {
        self.changed = changed
        self.unchanged = unchanged
        self.failed = failed
    }

    /// `true` when nothing failed.
    public var succeeded: Bool { failed == 0 }
}

/// How a bulk action turns the selected tasks into units of commands (issue #194). Pure, so
/// the rules are tested on Linux.
///
/// **No task is written twice.** A selected task's change cascades over its subtree
/// (completing and deleting a parent, moving it to another project: ``SubtreeCompletion``,
/// ``SubtreeDelete``, ``SubtreeMove``). A selected subtask whose parent (or any ancestor) is
/// selected too would otherwise be written by both:
/// - Move and Delete skip it (``covered(_:subtrees:)``): it moves and goes with its
///   parent. Moved on its own, it would leave its parent for the project's top level.
/// - Complete keeps it, but drops every command for a task an earlier unit already
///   writes (``units(for:skipping:commands:)``). So it is completed once, with its parent's
///   time, and still completed when the account keeps open subtasks (the parent's
///   completion then writes only the parent) or when the parent's cascade leaves it open
///   (a repeating subtask, which completes through the server).
public enum BulkPlan {
    /// The selected tasks that lie in another selected task's subtree.
    /// - Parameter subtrees: Each selected task's subtasks at any depth
    ///   (``Repository/subtree(of:)``); a task without an entry has none.
    public static func covered(_ tasks: [TaskItem], subtrees: [TaskID: [TaskItem]]) -> Set<TaskID> {
        let selected = Set(tasks.map(\.id))
        var covered: Set<TaskID> = []
        for task in tasks {
            for subtask in subtrees[task.id] ?? [] where subtask.id != task.id && selected.contains(subtask.id) {
                covered.insert(subtask.id)
            }
        }
        return covered
    }

    /// One unit per selected task, in the order given: the task's own command first, then
    /// what it cascades to (``commands``).
    ///
    /// Tasks in `skipping` get no unit. A command for a task that an earlier unit already
    /// writes is dropped; when that is the unit's first command (the task's own change),
    /// the whole unit is dropped, since its cascade was written with it. A task whose
    /// `commands` are empty (nothing to change) gets no unit either.
    /// - Returns: The units, and for each the selected task it belongs to.
    public static func units(
        for tasks: [TaskItem],
        skipping: Set<TaskID> = [],
        commands: (TaskItem) -> [Command]
    ) -> [(task: TaskItem, commands: [Command])] {
        var written: Set<TaskID> = []
        var units: [(task: TaskItem, commands: [Command])] = []
        var seen: Set<TaskID> = []
        for task in tasks where seen.insert(task.id).inserted && !skipping.contains(task.id) {
            let all = commands(task)
            guard let own = all.first, !written.contains(own.taskID) else { continue }
            var unit: [Command] = []
            for command in all where written.insert(command.taskID).inserted {
                unit.append(command)
            }
            units.append((task, unit))
        }
        return units
    }
}

extension TaskSelection {
    /// The task to select once the selected tasks `ids` leave `rows` (after a bulk Complete
    /// or Delete, issue #194): the first unselected row below the last selected one, else
    /// the nearest unselected row above it. `nil` when every row is selected or none of
    /// `ids` is a row. With one ID this is ``neighbour(of:in:)``.
    public static func neighbour(ofAll ids: Set<TaskID>, in rows: [TaskID]) -> TaskID? {
        guard let last = rows.lastIndex(where: { ids.contains($0) }) else { return nil }
        if let below = rows[(last + 1)...].first(where: { !ids.contains($0) }) { return below }
        return rows[..<last].last { !ids.contains($0) }
    }
}

extension TaskLists {
    /// Completes the open tasks of a multi-selection (issue #194), each with its open
    /// subtasks unless the account keeps them (``SubtreeCompletion``), all with one time and
    /// in **one undo step** ("Completed 3 tasks"; a single task keeps its own toast). A
    /// selected subtask whose parent is selected is completed once (``BulkPlan``).
    ///
    /// A repeating task completes through the server (issue #221): that needs a
    /// connection. Offline, the other tasks are still completed, and the repeating ones are
    /// the failure, with Retry and a banner that says they need a connection
    /// (``WriteFailure/completesRepeatingTask(among:)``). Completed tasks are left alone.
    /// No "Complete the parent too?" offer follows a bulk completion.
    @discardableResult
    public func completeAll(
        _ tasks: [TaskItem], onCompleted: ((Set<TaskID>) -> Void)? = nil
    ) async -> BulkOutcome {
        let date = now()
        let selection = BulkSelection(Set(tasks.map(\.id)), in: tasks).tasks
        let open = selection.filter { !$0.isCompleted && !$0.isDeleted }
        let plan = await SubtreePlan.read(open.map { .complete($0, at: date) }, from: repository)
        let result = await perform(plan, outcome: BulkOutcome(unchanged: selection.count - open.count)) { tasks in
            tasks.count == 1 ? .completed(title: tasks[0].title) : .completedTasks(count: tasks.count)
        }
        if result.succeeded { onCompleted?(Set(plan.units.flatMap { $0.commands.map(\.taskID) })) }
        return result
    }

    /// Marks the completed tasks of a multi-selection as not done (issue #194), one undo
    /// step ("Marked 3 tasks as not done"). Only those tasks: their subtasks stay as they
    /// are, as for one task. Open tasks are left alone.
    @discardableResult
    public func reopenAll(_ tasks: [TaskItem]) async -> BulkOutcome {
        var outcome = BulkOutcome()
        let selection = BulkSelection(Set(tasks.map(\.id)), in: tasks).tasks
        let targets = selection.filter(\.isCompleted)
        outcome.unchanged = selection.count - targets.count
        let units = BulkPlan.units(for: targets) { task in Command.uncomplete(task).map { [$0] } ?? [] }
        return await perform(units, of: targets.count, outcome: outcome) { tasks in
            tasks.count == 1 ? .reopened(title: tasks[0].title) : .reopenedTasks(count: tasks.count)
        }
    }

    /// Moves a multi-selection to the top level of a project, or out of every project
    /// (`nil`), each task with its subtree when its project changes (``SubtreeMove``), in
    /// one undo step ("Moved to Work"). A selected subtask whose parent is selected goes
    /// with its parent and keeps its place under it (``BulkPlan/covered(_:subtrees:)``).
    ///
    /// For what a menu or a sheet showed: when another owner has that project by now, nothing is moved
    /// (issue #81), and every task counts as failed, without a failure.
    @discardableResult
    public func moveAll(_ tasks: [TaskItem], to target: ShownProject?) async -> BulkOutcome {
        await undo.moving(to: target) { await moveAll(tasks, toProject: target?.id) }
            ?? BulkOutcome(failed: Set(tasks.map(\.id)).count)
    }

    /// ``moveAll(_:to:)`` into the project that has the ID now. Not for the app, as
    /// ``move(_:toProject:)``.
    @discardableResult
    package func moveAll(_ tasks: [TaskItem], toProject projectID: ProjectID?) async -> BulkOutcome {
        let selection = BulkSelection(Set(tasks.map(\.id)), in: tasks).tasks
        let action = UndoAction.moved(projectName: projects.name(for: projectID))
        return await undo.asChosenNow {
            let plan = await SubtreePlan.read(selection.map { .move($0, toProject: projectID) }, from: repository)
            return await perform(plan) { _ in action }
        }
    }

    /// Deletes a multi-selection, each task with its subtree (``SubtreeDelete``), every
    /// tombstone with one `deleted_at`, in one undo step ("Deleted 3 tasks"). No
    /// confirmation, as for one task. A selected subtask whose parent is selected is
    /// deleted with it. A task this client cannot delete (``TaskItem/canDelete``, an
    /// occurrence record) is refused and reported in the failure banner; the others are
    /// deleted.
    @discardableResult
    public func deleteAll(_ tasks: [TaskItem]) async -> BulkOutcome {
        let date = now()
        let selection = BulkSelection(Set(tasks.map(\.id)), in: tasks).tasks
        let plan = await SubtreePlan.read(selection.map { .delete($0, at: date) }, from: repository)
        return await perform(plan) { tasks in
            tasks.count == 1 ? .deleted(title: tasks[0].title) : .deletedTasks(count: tasks.count)
        }
    }

    /// Plans the open tasks of a multi-selection with a When choice (issue #194): the When
    /// picker's command for each task, one undo step ("Moved to Tomorrow",
    /// ``applyWhen(_:time:to:calendar:weekStart:weekend:)``). Completed tasks are left alone.
    /// - Parameter weekend: The day Weekend sets (``WhenPreferences/weekendDay``).
    @discardableResult
    public func applyWhenToAll(
        _ choice: WhenChoice, time: WhenTime = .keep, to tasks: [TaskItem], calendar: Calendar,
        weekend: WhenWeekendDay = .default
    ) async -> BulkOutcome {
        let selection = BulkSelection(Set(tasks.map(\.id)), in: tasks)
        let open = selection.openTasks
        let when = await applyWhen(choice, time: time, to: open, calendar: calendar, weekend: weekend)
        return BulkOutcome(
            changed: when.changed, unchanged: when.unchanged + selection.count - open.count, failed: when.failed)
    }

    /// Performs the units of a bulk action as one undo step and counts the selected tasks.
    /// - Parameter action: What the step did, named by the selected tasks it holds (the
    ///   stored step, and Retry's step for the rest).
    private func perform(
        _ units: [(task: TaskItem, commands: [Command])],
        of targets: Int,
        outcome: BulkOutcome,
        action: ([TaskItem]) -> UndoAction
    ) async -> BulkOutcome {
        await perform(SubtreePlan(units: units, readCount: targets), outcome: outcome, action: action)
    }

    /// ``perform(_:of:outcome:action:)`` for tasks with their subtrees. The tasks whose
    /// subtree could not be read are left as they are and kept for Retry with the rest.
    private func perform(
        _ plan: SubtreePlan, outcome: BulkOutcome = BulkOutcome(), action: ([TaskItem]) -> UndoAction
    ) async -> BulkOutcome {
        var outcome = outcome
        outcome.unchanged += plan.readCount - plan.units.count
        outcome.failed += plan.cancelled
        let tasks = plan.units.map(\.task) + plan.unread.map(\.task)
        guard !tasks.isEmpty else { return outcome }
        let performed = await undo.performUnits(plan) { indexes in action(indexes.map { tasks[$0] }) }
        outcome.changed += performed.stored
        outcome.failed += performed.failed + performed.notTried
        return outcome
    }
}

/// The multi-selection's strings (issue #194): the app's `Selection` String Catalog
/// (App/Shared/Selection/Selection.xcstrings) holds English and German text for exactly
/// these keys, which a Linux test checks. Every count in them is at least 2, so they need
/// no plural forms.
public enum SelectionStrings {
    /// The catalog's table name.
    public static let table = "Selection"

    public static let localizationKeys = [
        // What Undo and VoiceOver say (``UndoActionText``, the Mac's announcements).
        "Completed %lld tasks", "Marked %lld tasks as not done", "Deleted %lld tasks",
        // The inspector.
        "%lld Tasks Selected",
        "Choose an action in the Task menu or the context menu to apply it to all of them.",
        // The failure banner.
        "Couldn't save %lld changes", "Completing a repeating task needs a connection to your server.",
        // Move to Project… (⇧⌘M).
        "Move %lld tasks to",
    ]
}
