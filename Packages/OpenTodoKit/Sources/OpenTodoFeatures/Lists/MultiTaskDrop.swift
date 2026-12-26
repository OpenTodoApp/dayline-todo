import Foundation
import OpenTodoModel
import OpenTodoRepository

/// Dragging several selected tasks at once on the Mac. Each drop does for all of them what
/// the single-task drop in `TaskDragAndDrop.swift` does for one, as **one** undo step with
/// one failure and one Retry, like the bulk actions (``TaskLists/moveAll(_:toProject:)``).
/// The tasks keep the order they were dragged in, the list's order, at the place of the drop.
/// One task takes the single-task drop.
///
/// A drop moves what it can: a completed task and one the user may only view stay
/// (``TaskLists/canMove(_:)``), the others go.
extension TaskLists {
    /// The tasks a drag of the row of `task` takes along: every selected open task when the
    /// row is one of several selected ones, else that task alone, as in Finder and Mail.
    /// - Parameter rows: The rows the list shows, in display order.
    public func dragged(with task: TaskItem, selection: Set<TaskID>, in rows: [TaskItem]) -> [TaskItem] {
        guard selection.count > 1, selection.contains(task.id) else { return [task] }
        let tasks = BulkSelection(selection, in: rows).tasks.filter { !$0.isCompleted && !$0.isDeleted }
        return tasks.contains { $0.id == task.id } ? tasks : [task]
    }

    /// A drop of `tasks` on a project or the Inbox (`nil`) as the sidebar shows it: ``drop(_:onProject:)``,
    /// unless another owner has that project by now (issue #81).
    @discardableResult
    public func drop(_ tasks: [TaskItem], on target: ShownProject?) async -> Bool {
        await undo.moving(to: target) { await drop(tasks, onProject: target?.id) } ?? false
    }

    /// A drop of `tasks` on a project or the Inbox (`nil`) in the sidebar, each with its
    /// subtree (``moveAll(_:toProject:)``).
    @discardableResult
    package func drop(_ tasks: [TaskItem], onProject projectID: ProjectID?) async -> Bool {
        if tasks.count == 1 { return await drop(tasks[0], onProject: projectID) }
        return await undo.asChosenNow {
            guard await canDropNow(in: projectID) else { return false }
            let movable = tasks.filter(canMove)
            guard !movable.isEmpty else { return false }
            let moving = movable.filter { $0.projectID != projectID }
            guard !moving.isEmpty else { return true }
            return await moveAll(moving, toProject: projectID).succeeded
        }
    }

    /// A drop of `tasks` on a day in Upcoming: each gets that day and keeps its time, as
    /// with one (``drop(_:onDay:)``).
    @discardableResult
    public func drop(_ tasks: [TaskItem], onDay day: CalendarDay) async -> Bool {
        if tasks.count == 1 { return await drop(tasks[0], onDay: day) }
        let movable = tasks.filter(canMove)
        guard !movable.isEmpty else { return false }
        let units = movable.compactMap { planning($0, on: day).map { [$0] } }
        return await undo.perform(units: units, action: .scheduled(.date(day)))
    }

    /// A drop of `tasks` on the header of `heading`: they go last among `list`, its rows.
    @discardableResult
    public func drop(_ tasks: [TaskItem], onHeading heading: TaskListHeading, list: [TaskItem]) async -> Bool {
        await drop(tasks, at: list.count, in: list, heading: heading)
    }

    /// A drop of `tasks` among the rows of `heading` at `index`, the place in `list` as
    /// shown. Tasks of the heading and of the project's other headings go to that place,
    /// one after the other; tasks of another project move to this one with their subtrees
    /// and keep their position, as a single one does. A dragged subtask whose parent is
    /// dragged into the heading too stays under it.
    /// - Parameter list: The heading's rows as shown, in manual order.
    @discardableResult
    public func drop(_ tasks: [TaskItem], at index: Int, in list: [TaskItem], heading: TaskListHeading) async -> Bool {
        if tasks.count == 1 { return await drop(tasks[0], at: index, in: list, heading: heading) }
        return await undo.asChosenNow { await place(tasks, at: index, in: list, heading: heading) }
    }

    private func place(
        _ tasks: [TaskItem], at index: Int, in list: [TaskItem], heading: TaskListHeading
    ) async -> Bool {
        let target: (projectID: ProjectID?, sectionID: SectionID?) =
            switch heading {
            case .inbox: (nil, nil)
            case let .section(projectID, sectionID): (projectID, sectionID)
            }
        guard await canDropNow(in: target.projectID) else { return false }
        let movable = tasks.filter(canMove)
        let listed = Set(list.map(\.id))
        let moving = movable.filter { $0.projectID != target.projectID }
        // A task in no project that is not in the Inbox is planned: it stays, as alone.
        let placed = movable.filter {
            $0.projectID == target.projectID && (listed.contains($0.id) || target.projectID != nil)
        }
        guard !placed.isEmpty || !moving.isEmpty else { return false }
        if placed.isEmpty { return await drop(moving, onProject: target.projectID) }

        let fallback = (now().timeIntervalSince1970 * 1_000).rounded()
        let positions = TaskOrder.placing(placed, at: index, in: list, fallback: fallback, isWritable: canMove)
        let placedIDs = Set(placed.map(\.id))
        var units: [[Command]] = []
        for task in placed where !listed.contains(task.id) {
            guard let projectID = target.projectID, let position = positions[task.id] else { continue }
            let parent = task.parentID.flatMap { placedIDs.contains($0) ? $0 : nil }
            let place = TaskPlacement(
                projectID: projectID, sectionID: target.sectionID, parentID: parent, position: position)
            if let move = Command.move(task, to: place) { units.append([move]) }
        }
        let joinsHeading = !units.isEmpty
        for task in list {
            guard let position = positions[task.id], position != task.position else { continue }
            var edited = task
            edited.position = position
            if let command = Command.update(task, to: edited) { units.append([command]) }
        }

        var failed = false
        if !moving.isEmpty {
            var subtrees: [TaskID: [TaskItem]] = [:]
            for task in moving {
                do { subtrees[task.id] = try await repository.subtree(of: task.id) } catch { failed = true }
            }
            let targets = moving.filter { subtrees[$0.id] != nil }
            let team = await repository.currentTeam()
            units += BulkPlan.units(
                for: targets, skipping: BulkPlan.covered(targets, subtrees: subtrees)
            ) { task in
                SubtreeMove.commands(
                    moving: task, toProject: target.projectID, subtree: subtrees[task.id] ?? [], team: team)
            }.map(\.commands)
        }

        let action: UndoAction
        if joinsHeading, let projectID = target.projectID {
            action = .moved(projectName: await headingName(projectID, target.sectionID))
        } else if !moving.isEmpty {
            action = .moved(projectName: projects.name(for: target.projectID))
        } else {
            action = .reordered
        }
        let stored = await undo.perform(units: units, action: action)
        return stored && !failed
    }

    /// A drop of `tasks` at `index` of `rows`, one of Today's groups as shown: each goes
    /// there among the rows of its own group (``dropInDay(_:at:in:)``). Tasks of another
    /// group stay where they are.
    @discardableResult
    public func dropInDay(_ tasks: [TaskItem], at index: Int, in rows: [TaskItem]) async -> Bool {
        if tasks.count == 1 { return await dropInDay(tasks[0], at: index, in: rows) }
        let listed = Set(rows.map(\.id))
        let placed = tasks.filter {
            !$0.isCompleted && !$0.isDeleted && listed.contains($0.id) && today.dayOrderGroup(of: $0) != nil
        }
        guard !placed.isEmpty else { return false }
        var plan = DayDropPlan(
            rows: rows.map(\.id.rawValue), shown: today.dayOrderRows.map(\.id.rawValue),
            dragged: placed.map(\.id.rawValue), index: index)
        for task in placed {
            plan.place(task.id.rawValue, among: today.dayOrderGroup(of: task)?.map(\.id.rawValue) ?? [])
        }
        return await undo.perform([], placing: plan.commands(on: .today), action: .reordered)
    }

    /// A drop of `tasks` at `index` of `rows`, the rows of `day` in Upcoming as shown.
    /// Tasks of that day take the place of the drop in the day order; tasks from elsewhere
    /// get the day too, their time kept (``dropInUpcoming(_:at:in:day:)``).
    @discardableResult
    public func dropInUpcoming(_ tasks: [TaskItem], at index: Int, in rows: [TaskItem], day: CalendarDay) async
        -> Bool
    {
        if tasks.count == 1 { return await dropInUpcoming(tasks[0], at: index, in: rows, day: day) }
        let listed = Set(rows.map(\.id))
        let placed = tasks.filter { task in
            guard !task.isCompleted, !task.isDeleted else { return false }
            return listed.contains(task.id) ? upcoming.dayOrderGroup(of: task) != nil : canMove(task)
        }
        guard !placed.isEmpty else { return false }
        var plan = DayDropPlan(
            rows: rows.map(\.id.rawValue), shown: upcoming.dayOrderRows.map(\.id.rawValue),
            dragged: placed.map(\.id.rawValue), index: index)
        var planned: [Command] = []
        for task in placed {
            if listed.contains(task.id) {
                plan.place(task.id.rawValue, among: upcoming.dayOrderGroup(of: task)?.map(\.id.rawValue) ?? [])
            } else if let command = planning(task, on: day) {
                planned.append(command)
                plan.join(task.id.rawValue)
            }
        }
        return await undo.perform(
            planned, placing: plan.commands(on: .upcoming), action: planned.isEmpty ? .reordered : .scheduled(.date(day)))
    }

    /// The command that moves `task` to `day` with its time kept; `nil` when it is there.
    private func planning(_ task: TaskItem, on day: CalendarDay) -> Command? {
        var edited = task
        edited.due = DueEditing.due(task.due, on: day, calendar: upcoming.calendar)
        return Command.update(task, to: edited)
    }
}

extension TaskLists {
    /// The tasks a drop of `refs` moves, as stored now, in the order dragged and each once
    /// (every dragged row can name the whole selection). Empty (the drop does nothing) when
    /// the drop is refused (``DropRouting``) or no task is left that may be moved
    /// (``canMove(_:)``). Tasks of another owner are never looked up in this repository;
    /// ``refusedDrop`` then tells the user, so call this only once something was dropped.
    ///
    /// After a server restore another owner's task can have a dragged ID (issue #81). Within
    /// ``dropping(since:_:)`` it counts as gone when its project has another owner since the drag began.
    public func droppedTasks(_ refs: [TaskRef]) async -> [TaskItem] {
        let ids: [TaskID]
        switch DropRouting.tasks(of: refs, droppedInto: owner) {
        case let .success(dropped):
            ids = dropped
        case let .failure(refusal):
            refusedDrop.note(refusal)
            return []
        }
        var tasks: [TaskItem] = []
        for id in ids {
            if let task = await storedTask(id) { tasks.append(task) }
        }
        let replaced = await replacedSinceDrag(Set(tasks.compactMap(\.projectID)))
        tasks.removeAll { $0.projectID.map(replaced.contains) ?? false }
        guard await acceptsDrag(tasks) else { return [] }
        return tasks.filter(canMove)
    }
}

extension DropRouting {
    /// The tasks a drop of `tasks` into a window of `owner` moves, each once, or why the
    /// whole drop is refused.
    public static func tasks(of tasks: [TaskRef], droppedInto owner: RouteOwner) -> Result<[TaskID], Refusal> {
        task(of: tasks, droppedInto: owner).map { _ in
            var seen: Set<TaskID> = []
            return tasks.map(\.value).filter { seen.insert($0).inserted }
        }
    }
}

extension TaskOrder {
    /// The positions after a drop of `tasks` at `index` of `list`, the rows as shown: the
    /// dragged tasks one after the other, in the order given, with the other rows around
    /// them as they were. Holds every dragged task that could be placed and every row that
    /// had to be renumbered.
    ///
    /// Each task is placed right after the one before it in the new order
    /// (``plan(moving:in:_:isWritable:)``, ``placing(_:at:in:fallback:isWritable:)``), so a
    /// task that is already there is not written.
    static func placing(
        _ tasks: [TaskItem], at index: Int, in list: [TaskItem], fallback: Double, isWritable: (TaskItem) -> Bool
    ) -> [TaskID: Double] {
        let dragged = Set(tasks.map(\.id))
        let end = min(max(index, 0), list.count)
        var previous = list[..<end].last { !dragged.contains($0.id) }?.id
        var rows = list
        var positions = Dictionary(list.map { ($0.id, $0.position) }, uniquingKeysWith: { first, _ in first })
        for task in tasks {
            let plan: [ManualOrder.Change]?
            if rows.contains(where: { $0.id == task.id }) {
                let step: ManualOrder.Step = previous.map { .after($0.rawValue) } ?? .top
                plan = Self.plan(moving: task.id, in: rows, step, isWritable: isWritable)
            } else {
                let place = previous.flatMap { id in rows.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
                plan = Self.placing(task.id, at: place, in: rows, fallback: fallback, isWritable: isWritable)
                // Nowhere to put it: the tasks after it take its place.
                guard plan != nil else { continue }
                rows.append(task)
            }
            for change in plan ?? [] {
                guard let row = rows.firstIndex(where: { $0.id.rawValue == change.id }) else { continue }
                rows[row].position = change.position
                positions[rows[row].id] = change.position
            }
            rows.sort { ($0.position, $0.id.rawValue) < ($1.position, $1.id.rawValue) }
            previous = task.id
        }
        return positions
    }
}

/// The day order's moves for a drop of several tasks, one ``StructureIntent/placeInDayOrder(_:_:shown:page:pins:)``
/// each. Every move is planned on the rows as the ones before it leave them.
struct DayDropPlan {
    private struct Move {
        var id: String
        var placement: DayOrder.Placement
        var shown: [String]
        var pins: Bool
    }

    /// The rows of the group or day that took the drop.
    private(set) var rows: [String]
    /// Every row of the page that takes part in the day order.
    private var shown: [String]
    /// The row the next dragged task goes after; `nil` for the top.
    private var previous: String?
    /// The first row below the drop that is not dragged.
    private let next: String?
    private var moves: [Move] = []

    /// - Parameter index: The place of the drop in `rows` as shown.
    init(rows: [String], shown: [String], dragged: [String], index: Int) {
        let dragged = Set(dragged)
        let end = min(max(index, 0), rows.count)
        self.rows = rows
        self.shown = shown
        previous = rows[..<end].last { !dragged.contains($0) }
        next = rows[end...].first { !dragged.contains($0) }
    }

    /// `id`, one of ``rows``, goes to the drop among the rows of its `group`.
    mutating func place(_ id: String, among group: [String]) {
        defer { previous = id }
        let members = Set(group)
        let index = previous.flatMap { rows.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        let placement = DayOrder.placement(of: id, droppedAt: index, in: rows, group: rows.filter(members.contains))
        guard let placement else { return }
        add(id, placement, pins: false)
    }

    /// `id` comes to the rows from another day or list. The first one of a day without rows
    /// has no line.
    mutating func join(_ id: String) {
        defer { previous = id }
        // Where it is still listed, or first when it comes from another list.
        if !shown.contains(id) { shown.insert(id, at: 0) }
        guard let placement = next.map(DayOrder.Placement.before) ?? previous.map(DayOrder.Placement.after) else {
            rows.append(id)
            return
        }
        add(id, placement, pins: true)
    }

    private mutating func add(_ id: String, _ placement: DayOrder.Placement, pins: Bool) {
        moves.append(Move(id: id, placement: placement, shown: shown, pins: pins))
        Self.move(id, to: placement, in: &rows)
        Self.move(id, to: placement, in: &shown)
    }

    private static func move(_ id: String, to placement: DayOrder.Placement, in rows: inout [String]) {
        rows.removeAll { $0 == id }
        guard let anchor = rows.firstIndex(of: placement.anchor) else {
            rows.append(id)
            return
        }
        switch placement {
        case .before: rows.insert(id, at: anchor)
        case .after: rows.insert(id, at: anchor + 1)
        }
    }

    func commands(on page: DayOrderPage) -> [StructureCommand] {
        moves.map { move in
            StructureCommand(
                .placeInDayOrder(
                    TaskID(move.id), move.placement, shown: move.shown.map { TaskID($0) }, page: page, pins: move.pins))
        }
    }
}
