import OpenTodoModel

/// The rows of a day list as one window shows them (U6): each group's outline
/// (``TaskTree/rows(_:reserving:team:expandingAll:)``, with the subtasks the window has open)
/// and every row's task in display order. The rows on screen, the selection (Select mode, the
/// iPad's open task and its arrow keys), the focus given back after a task's detail, the
/// scroll position and the list's animation all take this one order, so they never disagree
/// about a row. On the Mac the list column and its window take it too: the rows, the list's
/// selection, ← and →, the reveal of the selected row, the Task menu, Services, the
/// inspector's task and the selection after a removal.
///
/// ``TaskLists/todayOutline`` and ``TaskLists/upcomingOutline(showingWaiting:)`` work it out
/// once per state of the list, of the window's open subtasks and of "Show tasks assigned to
/// others", and hand the same value out until one of them changes. A screen pass used to
/// work out every group's outline two or three times, Today with a new set of its IDs for
/// each group (audit, "View work and identity"); a pass of a Mac window nine or ten times,
/// with both halves of every planned group (`MacDayListMeasurementTests`).
///
/// A project's screen takes one as well, with a group for each heading: its model keeps it
/// (``ProjectSectionsModel/outline(in:)``).
public struct DayOutline<Group: Hashable> {
    /// One group of the list: a part of Today, a day of Upcoming or a planned group.
    public struct Section: Identifiable {
        public let group: Group
        /// The group's tasks in the list's order, without the subtasks the outline adds: where
        /// a drop among its rows lands (``Swift/Array/insertionIndex(_:in:)``).
        public let tasks: [TaskItem]
        /// The group's rows in display order, the open subtasks under their tasks.
        public let rows: [TaskTree.Row]
        public var id: Group { group }
    }

    /// The groups in the list's order.
    public let sections: [Section]
    /// Every group's rows one after the other, in display order: where the Mac's ← and →
    /// look up the selected row (``Swift/Array/outlineKeyTarget(_:)``).
    public let rows: [TaskTree.Row]
    /// Every row's task in display order: what Select mode takes, and on the Mac the list's
    /// selection, its window's Task menu and the selection after a removal.
    public let tasks: [TaskItem]
    /// The IDs of ``tasks``: the list's selection and keys on the iPad.
    public let taskIDs: [TaskID]
    /// The IDs of ``tasks`` as `TaskID.rawValue`: the scroll position, the focus given back
    /// after a detail and the list's animation.
    public let rowIDs: [String]
    private let positions: [Group: Int]

    init(_ sections: [Section]) {
        self.sections = sections
        rows = sections.flatMap(\.rows)
        tasks = rows.map(\.task)
        taskIDs = tasks.map(\.id)
        rowIDs = taskIDs.map(\.rawValue)
        positions = Dictionary(
            sections.enumerated().map { ($1.group, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// The rows of `group`; none for a group the list does not have.
    public func rows(of group: Group) -> [TaskTree.Row] {
        positions[group].map { sections[$0].rows } ?? []
    }
}

extension Array where Element == TaskTree.Row {
    /// What ← and → act on while `id` is the one selected row (audit F-6): its row, and its
    /// parent task when these rows show the parent too, also in another group. `nil` when no
    /// row shows `id`, so the key does nothing, as for a waiting task a planned group hides.
    public func outlineKeyTarget(_ id: TaskID) -> (row: TaskTree.Row, parent: TaskID?)? {
        guard let row = first(where: { $0.id == id }) else { return nil }
        let parent = row.task.parentID.flatMap { parent in contains { $0.id == parent } ? parent : nil }
        return (row, parent)
    }
}

/// A group of Upcoming's outline: a day, or a group of the planned part.
public enum UpcomingOutlineGroup: Hashable, Sendable {
    case day(CalendarDay)
    case planned(SectorPlan.Group)
}

extension SectorPlanGroup {
    /// Completing or rescheduling the last waiting task removes the switch.
    /// Keep the available tasks reachable even if the window remembers the switch.
    public func showsWaiting(in groups: Set<SectorPlan.Group>) -> Bool {
        !waiting.isEmpty && groups.contains(group)
    }
}

/// The latest outline of Today and of Upcoming in one window, each with the state it was
/// worked out for. One value each: a new state replaces it.
@MainActor
final class DayOutlines {
    struct TodayKey: Equatable {
        var list: Int
        var tree: Int
        var hidesOthersTasksFor: UserID?
    }

    struct UpcomingKey: Equatable {
        var list: UpcomingModel.Revision
        var tree: Int
        var showingWaiting: Set<SectorPlan.Group>
    }

    var today: (key: TodayKey, outline: DayOutline<TodayGroup>)?
    var upcoming: (key: UpcomingKey, outline: DayOutline<UpcomingOutlineGroup>)?
    /// For tests: how often an outline was worked out.
    private(set) var builds = 0

    func built() { builds += 1 }
}

extension TaskLists {
    /// Today's outline (``DayOutline``): Overdue, the day's tasks and This Evening
    /// (``TodayModel/sections``) with the subtasks this window has open. A subtask Today lists
    /// by itself is not repeated under its parent. The same value until Today, the window's
    /// subtasks or open branches, or "Show tasks assigned to others" change.
    public var todayOutline: DayOutline<TodayGroup> {
        // Read also when the value is there, so that whoever asks follows what it shows.
        let key = DayOutlines.TodayKey(
            list: today.revision, tree: tree.revision, hidesOthersTasksFor: team.hidesOthersTasksFor)
        if let stored = outlines.today, stored.key == key { return stored.outline }
        let listed = Set(today.tasks.map(\.id))
        let outline = DayOutline(
            today.sections.map { section in
                DayOutline.Section(
                    group: section.group, tasks: section.tasks, rows: dayRows(section.tasks, among: listed))
            })
        outlines.today = (key, outline)
        outlines.built()
        return outline
    }

    /// Upcoming's outline (``DayOutline``): its days (``UpcomingModel/sections``), then the
    /// planned groups (``UpcomingModel/planned``), each with the subtasks this window has open.
    /// The groups of `showingWaiting` show their waiting tasks instead of the others. A task
    /// Upcoming lists in its own place is not repeated under its parent (``UpcomingModel/listedIDs``).
    /// The same value until Upcoming, the window's subtasks or open branches, "Show tasks
    /// assigned to others" or `showingWaiting` change.
    public func upcomingOutline(showingWaiting: Set<SectorPlan.Group>) -> DayOutline<UpcomingOutlineGroup> {
        // Read also when the value is there, so that whoever asks follows what it shows.
        let key = DayOutlines.UpcomingKey(list: upcoming.revision, tree: tree.revision, showingWaiting: showingWaiting)
        if let stored = outlines.upcoming, stored.key == key { return stored.outline }
        let listed = upcoming.listedIDs
        func section(_ group: UpcomingOutlineGroup, _ tasks: [TaskItem]) -> DayOutline<UpcomingOutlineGroup>.Section {
            .init(group: group, tasks: tasks, rows: tasks.isEmpty ? [] : dayRows(tasks, among: listed))
        }
        let days = upcoming.sections.map { section(.day($0.day), $0.tasks) }
        let planned = upcoming.planned.map { group in
            section(.planned(group.group), group.showsWaiting(in: showingWaiting) ? group.waiting : group.tasks)
        }
        let outline = DayOutline(days + planned)
        outlines.upcoming = (key, outline)
        outlines.built()
        return outline
    }
}
