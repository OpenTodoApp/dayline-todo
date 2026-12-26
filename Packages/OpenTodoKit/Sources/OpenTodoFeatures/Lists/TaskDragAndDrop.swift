import Foundation
import OpenTodoModel
import OpenTodoRepository

/// A list that keeps its own manual order (issue #336): the Inbox, or one heading of a
/// project ("No section", or a section). Today has the account's day order instead
/// (``TaskLists/reorderInDay(_:_:page:)``, issue #390), which Upcoming's days share.
public enum TaskListHeading: Hashable, Sendable {
    case inbox
    /// A heading of `project`: a section, or "No section" (`nil`).
    case section(ProjectID, SectionID?)
}

/// Drag and drop of tasks, and the same moves for VoiceOver (issue #336;
/// docs/server-contract.md, "Ordering"). Every drop is one undo step, like the other edits:
///
/// | Drop | Writes | Undo toast |
/// |---|---|---|
/// | Among the rows of the same heading, or Move Up / Move Down | `position` (``TaskOrder``) | Order changed |
/// | Among the rows of another heading of the project, or on its header | `section_id`, `parent_id: null` and `position` in one batch | Moved to Project › Section |
/// | On a project or the Inbox in the sidebar | ``TaskLists/move(_:toProject:)`` (with the subtree) | Moved to … |
/// | On a day in Upcoming | the due date; a time stays | Moved to Tue 8 Dec |
///
/// Moving into another heading makes a subtask a task of that heading, as upstream's drop
/// on a section header does ("A subtask leaves its parent for that section", upstream
/// web/src/app/task-list/useListDrag.ts v1.15.0); its own subtasks stay where they are, as
/// for the task detail's Section.
extension TaskLists {
    /// Whether `task` may be dragged and moved by these actions: an open task the user may
    /// write. A viewer of a shared project writes no positions and moves nothing
    /// ("Viewers of shared projects write no positions", docs/server-contract.md,
    /// "Ordering"; the role check of ``TeamModel``, issue #159).
    public func canMove(_ task: TaskItem) -> Bool {
        !task.isDeleted && !task.isCompleted && !team.isReadOnly(task)
    }

    /// A target must still be a writable project of this workspace, or the Inbox.
    public func acceptsDrop(in projectID: ProjectID?) -> Bool {
        guard let projectID else { return true }
        return projects.project(projectID)?.isArchived == false && !team.isReadOnly(projectID)
    }

    /// The rendered target may outlive its project or the selected workspace, and a drag the owner of the
    /// project it was meant for (``dropping(since:_:)``).
    func canDropNow(in projectID: ProjectID?) async -> Bool {
        guard let projectID else { return true }
        guard let current = try? await repository.currentProjects(), await replacedSinceDrag([projectID]).isEmpty
        else { return false }
        return ProjectDestinations.accepts(projectID, in: current) && !team.isReadOnly(projectID)
    }

    /// Whether ``reorder(_:in:_:)`` would move `task` by `step` in `list` (VoiceOver's Move
    /// Up and Move Down are offered only then).
    public func canReorder(_ task: TaskItem, in list: [TaskItem], _ step: ManualOrder.Step) -> Bool {
        canMove(task) && TaskOrder.plan(moving: task.id, in: list, step, isWritable: canMove) != nil
    }

    /// Moves `task` by `step` among the rows of `list`, its heading's rows as shown in
    /// manual order. One undo step ("Order changed").
    /// - Returns: `true` when the change was stored or there was nothing to change.
    @discardableResult
    public func reorder(_ task: TaskItem, in list: [TaskItem], _ step: ManualOrder.Step) async -> Bool {
        guard canMove(task) else { return false }
        guard let plan = TaskOrder.plan(moving: task.id, in: list, step, isWritable: canMove) else { return true }
        return await undo.perform(Self.positionCommands(plan, in: list), action: .reordered, dependsOnFirst: true)
    }

    /// A drop of `task` among the rows of `heading` at `index`, as the list reports it
    /// (where the row goes in `list` as shown, which still holds it when it comes from
    /// this list). In the same heading it changes the order; from another heading of the
    /// project it moves the task there, at that place; from another project it moves the
    /// task to this one (``drop(_:onProject:)``).
    /// - Parameter list: The heading's rows as shown, in manual order.
    @discardableResult
    public func drop(_ task: TaskItem, at index: Int, in list: [TaskItem], heading: TaskListHeading) async -> Bool {
        await undo.asChosenNow { await place(task, at: index, in: list, heading: heading) }
    }

    private func place(_ task: TaskItem, at index: Int, in list: [TaskItem], heading: TaskListHeading) async -> Bool {
        guard canMove(task) else { return false }
        if case let .section(projectID, _) = heading, !(await canDropNow(in: projectID)) { return false }
        let target = TaskOrder.insertionIndex(index, moving: task.id, in: list)
        if list.contains(where: { $0.id == task.id }) {
            return await reorder(task, in: list, .index(target))
        }
        switch heading {
        case .inbox:
            // A task in no project that is not in the Inbox is planned (a date, Someday, a
            // time sector): it takes no plan away.
            guard task.projectID != nil else { return false }
            return await drop(task, onProject: nil)
        case let .section(projectID, sectionID):
            guard task.projectID == projectID else { return await drop(task, onProject: projectID) }
            let fallback = (now().timeIntervalSince1970 * 1_000).rounded()
            guard let plan = TaskOrder.placing(task.id, at: target, in: list, fallback: fallback, isWritable: canMove),
                let first = plan.first, first.id == task.id.rawValue,
                let move = Command.move(
                    task, to: TaskPlacement(projectID: projectID, sectionID: sectionID, position: first.position))
            else { return false }
            let others = Self.positionCommands(Array(plan.dropFirst()), in: list)
            let name = await headingName(projectID, sectionID)
            return await undo.perform([move] + others, action: .moved(projectName: name), dependsOnFirst: true)
        }
    }

    /// A drop of `task` at `index` of `rows`, a project's open tasks shown in one list
    /// without section headers (the Mac's project list): its rows interleave the
    /// headings by position. A task of the project stays in its heading and goes before the
    /// first row of that heading at or after the drop, or else after the last one before
    /// it; a task of another project moves to this one (``drop(_:onProject:)``).
    /// - Parameter rows: The list's rows as shown, which still hold the task when it comes
    ///   from this list.
    @discardableResult
    public func drop(_ task: TaskItem, at index: Int, inProjectRows rows: [TaskItem], of projectID: ProjectID) async
        -> Bool
    {
        guard canMove(task), await canDropNow(in: projectID) else { return false }
        guard task.projectID == projectID else { return await drop(task, onProject: projectID) }
        let heading = Self.headingRows(of: task, in: rows)
        let others = rows.filter { $0.id != task.id }
        let target = min(TaskOrder.insertionIndex(index, moving: task.id, in: rows), others.count)
        let inHeading = { (row: TaskItem) in heading.contains { $0.id == row.id } }
        let step: ManualOrder.Step
        if let next = others[target...].first(where: inHeading) {
            step = .before(next.id.rawValue)
        } else if let previous = others[..<target].last(where: inHeading) {
            step = .after(previous.id.rawValue)
        } else {
            return true
        }
        return await reorder(task, in: heading, step)
    }

    /// The rows of `rows` under the same heading as `task` (its project and section), the
    /// task included: what Move Up and Move Down move it among in a list that shows several
    /// headings without headers.
    public static func headingRows(of task: TaskItem, in rows: [TaskItem]) -> [TaskItem] {
        rows.filter { $0.projectID == task.projectID && $0.sectionID == task.sectionID }
    }

    /// A drop of `task` on the header of `heading` (or VoiceOver's Move to… with a heading):
    /// it goes last among `list`, the heading's rows.
    @discardableResult
    public func drop(_ task: TaskItem, onHeading heading: TaskListHeading, list: [TaskItem]) async -> Bool {
        await drop(task, at: list.count, in: list, heading: heading)
    }

    /// A drop of `task` on a project or the Inbox (`nil`) as the sidebar shows it: ``drop(_:onProject:)``,
    /// unless another owner has that project by now (issue #81).
    @discardableResult
    public func drop(_ task: TaskItem, on target: ShownProject?) async -> Bool {
        await undo.moving(to: target) { await drop(task, onProject: target?.id) } ?? false
    }

    /// A drop of `task` on a project or the Inbox (`nil`) in the sidebar: the Move to
    /// Project action (``move(_:toProject:)``), with its subtree. The task keeps its
    /// position, as upstream's project change does.
    @discardableResult
    package func drop(_ task: TaskItem, onProject projectID: ProjectID?) async -> Bool {
        await undo.asChosenNow {
            guard canMove(task), await canDropNow(in: projectID) else { return false }
            guard task.projectID != projectID else { return true }
            return await move(task, toProject: projectID)
        }
    }

    /// A drop of `task` on a day in Upcoming (its week strip or its list): the due date
    /// moves to `day`; a time and its time zone stay, and a task without a due date gets
    /// the day without a time. A planned task leaves Someday or its time sector with it
    /// (``Command/update(_:to:id:)``).
    @discardableResult
    public func drop(_ task: TaskItem, onDay day: CalendarDay) async -> Bool {
        guard canMove(task) else { return false }
        var edited = task
        edited.due = DueEditing.due(task.due, on: day, calendar: upcoming.calendar)
        guard let command = Command.update(task, to: edited) else { return true }
        return await undo.perform(command, action: .scheduled(.date(day)))
    }

    /// The task with `id` as stored now (a drop carries only the ID), or `nil` when it is
    /// gone.
    public func storedTask(_ id: TaskID) async -> TaskItem? {
        try? await repository.currentTask(id)
    }

    /// "Project › Section", or "Project" for No section, as the task detail's Section names
    /// it in the undo toast.
    func headingName(_ projectID: ProjectID, _ sectionID: SectionID?) async -> String? {
        var section: String?
        if let sectionID {
            section = try? await repository.currentSections(projectID).first { $0.id == sectionID }?.name
        }
        let name = [projects.name(for: projectID), section].compactMap { $0 }
            .joined(separator: UndoAction.headingSeparator)
        return name.isEmpty ? nil : name
    }

    /// The `update` commands of the position changes of `plan`, for the tasks of `list`.
    static func positionCommands(_ plan: [ManualOrder.Change], in list: [TaskItem]) -> [Command] {
        let byID = Dictionary(list.map { ($0.id.rawValue, $0) }, uniquingKeysWith: { first, _ in first })
        return plan.compactMap { change in
            guard var edited = byID[change.id] else { return nil }
            let task = edited
            edited.position = change.position
            return Command.update(task, to: edited)
        }
    }
}

/// Today's and Upcoming's order by hand (issue #390): the day order they share upstream,
/// a list of task IDs on the account's preferences (``DayOrder``), never a task's
/// `position`. A drag among a group's rows and Move Up / Move Down write it as one undo
/// step ("Order changed"). While the page is under another order (it follows the account's
/// `today_sort_by` and `today_sort_dir`, or `upcoming_sort_by` and `upcoming_sort_dir`),
/// the first move switches that page to the day order ascending in the same batch, seeded
/// with the rows as shown, as the web app does; Undo restores the previous order too.
///
/// The order is the user's own, so a task of a project they may only view can be placed
/// too ("placing a task in one's own order needs no edit right, because the list is
/// personal", upstream OpenSpec change day-manual-order, D2). A task moves within its
/// group: in Today the day's tasks or This Evening, in Upcoming its day, and with day
/// parts on its part of the day. Overdue keeps its order. Moving a Today task into
/// another group is the row's Schedule action; in Upcoming a drop at a line in another
/// day moves the task there (``dropInUpcoming(_:at:in:day:)``).
extension TaskLists {
    /// Whether ``reorderInDay(_:_:page:)`` would move `task` by `step` (Move Up and Move
    /// Down are offered only then).
    public func canReorderInDay(_ task: TaskItem, _ step: ManualOrder.Step, page: DayOrderPage = .today) -> Bool {
        dayPlacement(of: task, step, page: page) != nil
    }

    /// Moves `task` by `step` among the rows of its group in Today, or of its day in
    /// Upcoming.
    /// - Returns: `true` when the change was stored or there was nothing to change.
    @discardableResult
    public func reorderInDay(_ task: TaskItem, _ step: ManualOrder.Step, page: DayOrderPage = .today) async -> Bool {
        guard let placement = dayPlacement(of: task, step, page: page) else { return true }
        return await place(task, inDayOrder: placement, page: page)
    }

    /// A drop of `task` at `index` of `rows`, one of Today's groups as shown (which still
    /// holds the task): it goes there among the rows of its own group. A task of another
    /// group stays where it is.
    @discardableResult
    public func dropInDay(_ task: TaskItem, at index: Int, in rows: [TaskItem]) async -> Bool {
        guard !task.isCompleted, !task.isDeleted, rows.contains(where: { $0.id == task.id }),
            let group = today.dayOrderGroup(of: task)
        else { return false }
        let placement = DayOrder.placement(
            of: task.id.rawValue, droppedAt: index, in: rows.map(\.id.rawValue), group: group.map(\.id.rawValue))
        guard let placement else { return true }
        return await place(task, inDayOrder: placement, page: .today)
    }

    /// A drop of `task` at `index` of `rows`, the rows of `day` in Upcoming as shown
    /// (which still hold the task when it is listed that day).
    ///
    /// - On its own day it goes there among the rows of its group (the day, or with day
    ///   parts on its part of that day): the day order alone, "Order changed".
    /// - From another day (or from another list) it moves to `day` as
    ///   ``drop(_:onDay:)`` moves it and takes the place of the drop in the day order, as
    ///   **one undo step** ("Dropped at a line in another day …, a task takes it too,
    ///   keeping its time, with one **Undo**", upstream docs/arrange-built-in-views.md
    ///   v1.15.0). The date needs the right to edit the task; a viewer's task stays.
    ///   Upcoming switches to the day order with it, as in the web app. A day without
    ///   rows gives no line: the date alone. With day parts on the task keeps its part
    ///   (this client does not write the part with a drop), so it is listed with the
    ///   rows of its part.
    @discardableResult
    public func dropInUpcoming(_ task: TaskItem, at index: Int, in rows: [TaskItem], day: CalendarDay) async -> Bool {
        guard !task.isCompleted, !task.isDeleted else { return false }
        let ids = rows.map(\.id.rawValue)
        if rows.contains(where: { $0.id == task.id }) {
            guard let group = upcoming.dayOrderGroup(of: task) else { return false }
            let placement = DayOrder.placement(
                of: task.id.rawValue, droppedAt: index, in: ids, group: group.map(\.id.rawValue))
            guard let placement else { return true }
            return await place(task, inDayOrder: placement, page: .upcoming)
        }
        guard canMove(task) else { return false }
        var edited = task
        edited.due = DueEditing.due(task.due, on: day, calendar: upcoming.calendar)
        guard let command = Command.update(task, to: edited) else { return true }
        let line: DayOrder.Placement? =
            ids.indices.contains(index) ? .before(ids[index]) : ids.last.map { .after($0) }
        guard let line else { return await undo.perform(command, action: .scheduled(.date(day))) }
        // The page as shown, with the task where it is still listed, or first when it
        // comes from another list: the plan moves it to the line.
        var shown = upcoming.dayOrderRows.map(\.id)
        if !shown.contains(task.id) { shown.insert(task.id, at: 0) }
        let place = StructureCommand(.placeInDayOrder(task.id, line, shown: shown, page: .upcoming, pins: true))
        return await undo.perform(command, then: place, action: .scheduled(.date(day)))
    }

    private func dayPlacement(of task: TaskItem, _ step: ManualOrder.Step, page: DayOrderPage) -> DayOrder.Placement? {
        guard !task.isCompleted, !task.isDeleted else { return nil }
        return switch page {
        case .today: today.dayOrderPlacement(of: task, step)
        case .upcoming: upcoming.dayOrderPlacement(of: task, step)
        }
    }

    private func place(_ task: TaskItem, inDayOrder placement: DayOrder.Placement, page: DayOrderPage) async -> Bool {
        let shown =
            switch page {
            case .today: today.dayOrderRows
            case .upcoming: upcoming.dayOrderRows
            }
        let command = StructureCommand(.placeInDayOrder(task.id, placement, shown: shown.map(\.id), page: page))
        guard let error = await undo.perform(command, action: .reordered) else { return true }
        // Already there: nothing to store.
        return (error as? StructureError) == .cannotMove
    }
}

/// What VoiceOver's **Move to…** offers on a row (issue #336): the places a drag could
/// take the task to on this screen. The sidebar's projects and the Inbox are the row's
/// Move to Project action.
public enum TaskMoveChoices {
    /// The other headings of a project screen: every heading but the one `task` is listed
    /// under, in the screen's order.
    public static func headings(for task: TaskItem, in items: [ProjectSectionItem]) -> [ProjectSectionItem] {
        items.filter { item in !item.tasks.contains { $0.id == task.id } }
    }

    /// The days of Upcoming's week strip but `current`, the day the task is listed on.
    public static func days(_ days: [CalendarDay], except current: CalendarDay?) -> [CalendarDay] {
        days.filter { $0 != current }
    }
}

/// The ordering catalog (App/Shared/Ordering/Ordering.xcstrings, issue #336): the undo text
/// of a task moved within its list, the VoiceOver actions that move a task and the alert after
/// a drop of another account's tasks (issue #54).
public enum OrderingStrings {
    /// The table's name.
    public static let table = "Ordering"

    /// Every key of the catalog.
    public static let localizationKeys: [String] = [
        // Undo (UndoActionText, and the Mac's Edit menu)
        "Order changed", "Reorder",
        // VoiceOver actions on a task row and the Move to… choices
        "Move Up", "Move Down", "Move to…", "Move “%@” to", "Cancel",
        // The alert after a drop from another account (RefusedDropNotice)
        "Nothing was moved", "Tasks from another account can’t be dropped here.",
    ]
}
