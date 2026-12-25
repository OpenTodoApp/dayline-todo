import Foundation
import OpenTodoModel
import OpenTodoRepository

/// A due date picked from a menu without opening the task (docs/design.md, "View and
/// edit details", Row actions: Schedule). "Pick date…" is the detail's date picker,
/// not an option here.
public enum ScheduleOption: Hashable, Sendable, CaseIterable {
    case today
    case tomorrow
    /// The first day of next week, by the account's week start (`user_prefs.week_start`,
    /// ``WeekStart``; the device calendar's while the account has none), as the When
    /// picker's Next Week (``WhenPlanner/nextWeekDay``).
    case nextWeek
    /// Removes the due date.
    case noDate

    /// The due day this option sets with `planner`'s today, day start and week start
    /// (the When picker's days); `nil` removes the due date.
    public func day(in planner: WhenPlanner) -> CalendarDay? {
        switch self {
        case .today: planner.today
        case .tomorrow: planner.today.adding(days: 1)
        case .nextWeek: planner.nextWeekDay
        case .noDate: nil
        }
    }

    /// The due day this option sets, seen from `now`; `nil` removes the due date.
    /// - Parameters:
    ///   - weekStart: The account's week start, for Next Week.
    ///   - dayStartMinutes: The account's day start (``DayStart``): before it, today is
    ///     still the previous day.
    public func day(
        now: Date, calendar: Calendar, weekStart: WeekStart = .system, dayStartMinutes: Int = 0
    ) -> CalendarDay? {
        day(in: WhenPlanner(now: now, calendar: calendar, weekStart: weekStart, dayStartMinutes: dayStartMinutes))
    }
}

/// Changing a due date keeps an existing time and time zone; a new due date is all-day.
enum DueEditing {
    /// `existing` on `day` as the viewer's `calendar` counts it, by the When picker's rule
    /// (``WhenPlanner/due(for:time:existing:)``): a due with a zone of its own lands on that
    /// day for the viewer, which can be another date in its zone.
    static func due(_ existing: Due?, on day: CalendarDay?, calendar: Calendar) -> Due? {
        guard let day else { return nil }
        // A chosen date names its day itself, so the planner's clock plays no part.
        return WhenPlanner(now: .distantPast, calendar: calendar).due(for: .date(day), existing: existing)
    }
}

extension TaskLists {
    /// Schedules `task` from a menu (Mac Task menu and context menu). Undoable. The days
    /// are the When picker's (``whenPlanner(calendar:weekStart:weekend:)``): today from the
    /// account's day start, Next Week from its week start (``Repository/currentWeekStart()``).
    /// - Returns: `true` when the change was stored (or there was nothing to change).
    @discardableResult
    public func schedule(_ task: TaskItem, _ option: ScheduleOption, calendar: Calendar) async -> Bool {
        let weekStart = option == .nextWeek ? await repository.currentWeekStart() : .system
        return await schedule(
            task, on: option.day(in: whenPlanner(calendar: calendar, weekStart: weekStart)), calendar: calendar)
    }

    /// Sets the due day of `task` as `calendar` counts days, keeping an existing time; `nil`
    /// removes it. Undoable.
    @discardableResult
    public func schedule(_ task: TaskItem, on day: CalendarDay?, calendar: Calendar) async -> Bool {
        var edited = task
        edited.due = DueEditing.due(task.due, on: day, calendar: calendar)
        guard let command = Command.update(task, to: edited) else { return true }
        return await undo.perform(command, action: .dueChanged)
    }

    /// Moves `task` to the top level of a project, or out of every project (`nil`), with
    /// its whole subtree when the project changes (``SubtreeMove``). One undo step.
    ///
    /// For what a menu or a sheet showed: when another owner has that project by now, nothing is moved
    /// (issue #81).
    /// - Returns: `true` when every change was stored (or there was nothing to change).
    @discardableResult
    public func move(_ task: TaskItem, to target: ShownProject?) async -> Bool {
        await undo.moving(to: target) { await move(task, toProject: target?.id) } ?? false
    }

    /// ``move(_:to:)`` into the project that has the ID now. The app can't call it: what it shows can be
    /// older, so it takes ``move(_:to:)``.
    @discardableResult
    package func move(_ task: TaskItem, toProject projectID: ProjectID?) async -> Bool {
        await undo.asChosenNow {
            await SubtreeMove.perform(
                task, toProject: projectID, undo: undo,
                action: .moved(projectName: projects.name(for: projectID)))
        }
    }

    /// Deletes `task` with its whole subtree (``SubtreeDelete``, issue #148): every task
    /// with the same `deleted_at`, in one undo step with the "Deleted" toast
    /// (``UndoAction/deleted(title:)``). No confirmation, as upstream. A task this client
    /// cannot delete (``TaskItem/canDelete``) is refused with the write failure.
    /// - Returns: `true` when every deletion was stored.
    @discardableResult
    public func delete(_ task: TaskItem) async -> Bool {
        await SubtreeDelete.perform(task, at: now(), undo: undo)
    }

    /// Sets the priority of one or several tasks (the Mac's selection, Task › Priority
    /// ⌥⌘1–⌥⌘4): 1 (highest) to 3, or 4 for no priority (``TaskItem/defaultPriority``).
    /// Each task gets its own `update` command, and they are one undo step
    /// (``UndoCoordinator/perform(_:action:)``): Undo restores every task's previous
    /// priority. Tasks that already have `priority`, and repeats of a task, are left
    /// alone.
    /// - Returns: `true` when every change was stored (or there was nothing to change);
    ///   `false` for a priority outside 1...4.
    @discardableResult
    public func setPriority(_ tasks: [TaskItem], _ priority: Int) async -> Bool {
        guard (1...TaskItem.defaultPriority).contains(priority) else { return false }
        var seen: Set<TaskID> = []
        let commands = tasks.compactMap { task -> Command? in
            guard seen.insert(task.id).inserted else { return nil }
            var edited = task
            edited.priority = priority
            return Command.update(task, to: edited)
        }
        return await undo.perform(commands, action: .priorityChanged(priority: priority))
    }
}

/// A project with its sub-projects, for a sidebar outline with disclosure triangles.
public struct ProjectNode: Identifiable, Hashable, Sendable {
    public var project: Project
    /// Sub-projects in list order; `nil` (not empty) when there are none, so an
    /// outline shows no disclosure triangle.
    public var children: [ProjectNode]?

    public init(project: Project, children: [ProjectNode]? = nil) {
        self.project = project
        self.children = children
    }

    public var id: ProjectID { project.id }
}

extension ProjectsModel {
    /// The projects as a tree, in display order.
    public var tree: [ProjectNode] { Self.tree(of: rows) }

    /// Builds the tree from depth-first rows (``hierarchy(of:)``).
    public static func tree(of rows: [ProjectRow]) -> [ProjectNode] {
        var index = 0
        func nodes(atDepth depth: Int) -> [ProjectNode] {
            var result: [ProjectNode] = []
            while index < rows.count, rows[index].depth >= depth {
                let row = rows[index]
                index += 1
                let children = nodes(atDepth: row.depth + 1)
                result.append(ProjectNode(project: row.project, children: children.isEmpty ? nil : children))
            }
            return result
        }
        return nodes(atDepth: 0)
    }
}

/// Moving a task to another project takes its subtree along (issue #125). A subtask must
/// be in its parent's project, and neither REST nor sync cascades a move: the client
/// writes every task of the tree itself (docs/server-contract.md, "Nesting and
/// sections"). Each subtask, at any depth, keeps its parent and loses its section, which
/// belongs to the old project. All the moves are one undo step.
///
/// Moving within the same project (to its top level, or to a section with
/// ``Command/move(_:to:id:)``) leaves the subtasks where they are.
///
/// A move into another sharing scope (into or out of a shared project) is one command:
/// the repository copies the task with its whole subtree into the destination and
/// tombstones the originals (``StructureIntent/moveTaskAcrossScopes(_:to:)``, issue #334).
enum SubtreeMove {
    /// The commands that move `task` to the top level of `projectID` (`nil`: no project)
    /// and, when that changes its project within one sharing scope, every task of
    /// `subtree` along: `task` first, then `subtree` in the order given. Empty when `task`
    /// is already there.
    /// - Parameter subtree: The task's subtasks at any depth (``Repository/subtree(of:)``).
    /// - Parameter team: The user's shared projects, which tell a move across sharing
    ///   scopes.
    static func commands(
        moving task: TaskItem, toProject projectID: ProjectID?, subtree: [TaskItem], team: Team = .none
    ) -> [Command] {
        guard let move = Command.move(task, toProject: projectID) else { return [] }
        guard task.projectID != projectID, !team.crossesSharing(from: task.projectID, to: projectID) else {
            return [move]
        }
        return [move]
            + subtree.compactMap { subtask in
                Command.move(subtask, to: TaskPlacement(projectID: projectID, parentID: subtask.parentID))
            }
    }

    /// Moves `task` with its subtree as stored now, as one undo step
    /// (``UndoCoordinator/perform(_:action:playsCompletionFeedback:onStored:)``).
    /// - Returns: `true` when every change was stored (or there was nothing to change).
    @MainActor
    static func perform(
        _ task: TaskItem,
        toProject projectID: ProjectID?,
        undo: UndoCoordinator,
        action: UndoAction,
        on opened: OpenedTask? = nil
    ) async -> Bool {
        await undo.perform(.move(task, toProject: projectID), action: action, on: opened)
    }
}

/// Completing a task completes its open subtasks with it (issue #136), as the official
/// app does: "Completing a parent SHALL also complete every open descendant, one
/// completion operation per task, … unless the account chose to keep open subtasks"
/// (upstream openspec/specs/subtasks/spec.md v1.15.0, "Completing a parent"). Neither REST
/// nor sync cascades a completion, so the client writes every task itself
/// (docs/server-contract.md, "Nesting and sections").
///
/// - Every open descendant at any depth, with the parent's completion time, in one undo
///   step: one toast with the parent's completion text, and Undo reopens exactly the tasks
///   this completion wrote (subtasks that were already completed stay completed).
/// - Never asks. With `user_prefs.complete_subtasks` `"keep"`
///   (``Repository/keepsOpenSubtasks()``) only the parent is completed; its open
///   subtasks stay open, and only the parent shows them until it is open again (issue #136).
/// - A repeating parent rolls forward upstream and leaves its subtasks alone: only the
///   parent's command is issued, which the repository sends as an occurrence action
///   (issue #221, ``Repository/actOnOccurrence(_:)``).
/// - A descendant that is a repeating series is left open (it is not completed as a field
///   write, ``UnsupportedWrite/recurringCompletion``). Its completed parent
///   shows it then, as with `"keep"`.
/// - Reopening a task reopens only that task.
enum SubtreeCompletion {
    /// The commands that complete `task` at `date` and, unless `keepsOpenSubtasks`, every
    /// open task of `subtree` at the same time: `task` first, then `subtree` in the order
    /// given.
    /// - Parameter subtree: The task's subtasks at any depth (``Repository/subtree(of:)``).
    static func commands(
        completing task: TaskItem, at date: Date, subtree: [TaskItem], keepsOpenSubtasks: Bool
    ) -> [Command] {
        let complete = Command.complete(task, at: date)
        guard !keepsOpenSubtasks, task.unsupportedWrite(for: complete) == nil else { return [complete] }
        return [complete]
            + subtree.compactMap { subtask in
                guard !subtask.isCompleted, !subtask.isDeleted else { return nil }
                let command = Command.complete(subtask, at: date)
                return subtask.unsupportedWrite(for: command) == nil ? command : nil
            }
    }

    /// Reads the setting and, when needed, the subtree as stored now, and returns
    /// ``commands(completing:at:subtree:keepsOpenSubtasks:)``.
    /// - Throws: When the subtree cannot be read, or the calling task was cancelled:
    ///   nothing may be written then.
    static func commands(
        completing task: TaskItem, at date: Date, repository: any Repository
    ) async throws -> [Command] {
        guard task.unsupportedWrite(for: .complete(task, at: date)) == nil else { return [.complete(task, at: date)] }
        let keeps = await repository.currentKeepsOpenSubtasks()
        guard !keeps else { return [.complete(task, at: date)] }
        let subtree = try await repository.subtree(of: task.id)
        return commands(completing: task, at: date, subtree: subtree, keepsOpenSubtasks: false)
    }
}

/// A completion from outside the app's screens, the Watch (issue #148), completes the
/// task's open subtasks too, like a completion on the iPhone (``SubtreeCompletion``):
/// `PhoneWatchBridge` performs every Watch command through it.
public enum CompletionCascade {
    /// Performs `command`. A `complete` then also completes every open subtask of its task,
    /// at any depth and with the same time, unless the account keeps open subtasks
    /// (``Repository/keepsOpenSubtasks()``). The subtasks' completions are best effort:
    /// `command` itself was stored, so a subtask that cannot be completed (a repeating
    /// series, or a failed write) stays open under its completed parent.
    /// Every other command is performed as it is.
    ///
    /// - Parameter shown: the row the change was made on. When another task has its ID now
    ///   (``Repository/perform(_:for:ifUnchangedSince:)``, issue #81), nothing is written, and no
    ///   subtask of that one either.
    /// - Returns: The ID of `command` (the Watch's own command ID).
    /// - Throws: The errors of performing `command` itself, before any subtask is touched.
    @discardableResult
    public static func perform(
        _ command: Command, for shown: ShownTask? = nil, on repository: any Repository, fromWatch: Bool = false
    ) async throws -> CommandID {
        let (id, shown) = (command.id, shown ?? ShownTask(command.taskID))
        if fromWatch, let live = repository as? LiveRepository {
            guard try await live.performFromWatch(command, for: shown) else { return id }
        } else {
            _ = try await repository.perform(command, for: shown, ifUnchangedSince: nil)
        }
        guard case let .complete(_, taskID, completedAt, _) = command,
            !(await repository.currentKeepsOpenSubtasks()),
            let subtree = try? await repository.subtree(of: taskID)
        else { return id }
        for subtask in subtree where !subtask.isCompleted && !subtask.isDeleted {
            let complete = Command.complete(subtask, at: completedAt)
            guard subtask.unsupportedWrite(for: complete) == nil else { continue }
            _ = try? await repository.perform(complete, for: shown, ifUnchangedSince: nil)
        }
        return id
    }
}

/// Deleting a task deletes its whole subtree with it (issue #136): "Deleting a task SHALL
/// also soft-delete every descendant, one tombstone operation per task" (upstream
/// openspec/specs/subtasks/spec.md v1.15.0, "Deleting a parent"). REST and sync don't
/// cascade, so the client writes every tombstone itself. One undo step; Undo restores
/// exactly the tasks this deletion wrote. No confirmation: upstream asks only before a bulk
/// delete of more than 20 tasks, which this client does not have.
///
/// A task this client cannot delete (an occurrence record of a series,
/// ``UnsupportedWrite/occurrenceDelete``) is not deleted: as the parent, only its own
/// command is issued and refused as before; as a descendant, it is left as it is.
///
/// Every tombstone of one deletion has the same `deleted_at` (issue #148,
/// ``Command/delete(_:at:id:)``), as upstream writes it: its Trash restores with a parent
/// the descendants that share the parent's time.
///
/// The app's Delete action (iPhone row menu and task detail, Mac Task menu and context
/// menu) is ``TaskLists/delete(_:)`` and ``TaskDetailModel/delete()``.
enum SubtreeDelete {
    /// The commands that delete `task` and every task of `subtree` at `date`: `task` first,
    /// then `subtree` in the order given, all with the same deletion time.
    /// - Parameter subtree: The task's subtasks at any depth (``Repository/subtree(of:)``).
    static func commands(deleting task: TaskItem, subtree: [TaskItem], at date: Date) -> [Command] {
        let delete = Command.delete(task, at: date)
        guard task.unsupportedWrite(for: delete) == nil else { return [delete] }
        return [delete]
            + subtree.compactMap { subtask in
                guard !subtask.isDeleted else { return nil }
                let command = Command.delete(subtask, at: date)
                return subtask.unsupportedWrite(for: command) == nil ? command : nil
            }
    }

    /// Deletes `task` with its subtree as stored now, as one undo step
    /// (``UndoCoordinator/perform(_:action:playsCompletionFeedback:onStored:)``).
    /// - Returns: `true` when every change was stored.
    @MainActor
    static func perform(
        _ task: TaskItem, at date: Date, undo: UndoCoordinator, on opened: OpenedTask? = nil
    ) async -> Bool {
        await undo.perform(.delete(task, at: date), action: .deleted(title: task.title), on: opened)
    }
}
