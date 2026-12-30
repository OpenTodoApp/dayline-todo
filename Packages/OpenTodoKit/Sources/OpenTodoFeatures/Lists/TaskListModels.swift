import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// One group of the Today list (Overdue, the day's tasks or This Evening) with its tasks.
public struct TodaySection: Identifiable, Hashable, Sendable {
    public var group: TodayGroup
    public var tasks: [TaskItem]

    public init(group: TodayGroup, tasks: [TaskItem]) {
        self.group = group
        self.tasks = tasks
    }

    public var id: TodayGroup { group }
}

/// The Today destination: Overdue, the day's tasks and This Evening (WP-27b).
///
/// While the account has day parts on (``Repository/groupsTodayByDayPart()``), the buckets
/// are in the due order by part of the day (``TodayBuckets/orderedByDayPart(calendar:)``,
/// issue #166); grouping them under Morning and Afternoon is the screen's (#134).
///
/// Today follows the order the account chose (``Repository/dayOrder()``, issue #390;
/// upstream `user_prefs.today_sort_by` and `today_sort_dir`): the day's tasks and This
/// Evening are in it (``DayOrder/sorted(_:by:)``). In the day order (``DayOrder``) the
/// tasks placed by hand come first, in the stored order, then the others in the due
/// order. Rows move by hand under every order: the first move under another order
/// switches the account to the day order, seeded with the rows as shown, as the web app
/// does (``TaskLists/reorderInDay(_:_:page:)``). With day parts on, the
/// part of the day stays the first key ("Manual order keeps the part as the first key
/// within a day, then the stored rank", upstream OpenSpec change day-manual-order, D4).
/// Overdue (upstream "Earlier") keeps its order.
///
/// Tasks assigned to someone else are left out unless "Show tasks assigned to others" is on
/// (``TeamModel``, issue #159).
@Observable
@MainActor
public final class TodayModel {
    /// The latest Overdue, Today and This Evening sections, as the list shows them.
    public var buckets: TodayBuckets { shown.buckets }
    /// The repository's buckets in display order, others' tasks included.
    private var ordered = TodayBuckets()
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    /// `true` while the account has day parts on (`user_prefs.day_parts`).
    public private(set) var usesDayParts = false
    /// The account's day order as stored (`user_prefs.today_sort_by`, `today_sort_dir`,
    /// `today_manual_order`).
    public private(set) var dayOrder = DayOrderSettings.none

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    /// The account's team, for the tasks assigned to others; `nil` shows every task.
    public let team: TeamModel?
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let calendars: CalendarProvider
    private var calendar: Calendar { calendars.current }
    /// The repository's latest buckets, before the order by part of the day.
    @ObservationIgnored private var latest = TodayBuckets()
    /// The day order's places in the rows as shown, built on first use (``dayOrderIndex``).
    @ObservationIgnored private var storedDayOrderIndex: DayOrderIndex?
    /// Counts the states of ``ordered``: ``show()`` makes a new one.
    @ObservationIgnored private var orderedRevision = 0
    /// The groups as shown, worked out on first use (``shown``).
    @ObservationIgnored private var storedShown: Shown?
    /// For tests: how often the shown groups were worked out.
    @ObservationIgnored private(set) var shownComputations = 0

    /// - Parameters:
    ///   - calendar: Pins one calendar (tests, previews); `nil` follows `calendars`.
    ///   - calendars: The user's calendar: a due time is placed in a part of the day in its
    ///     zone, again when that changes.
    public init(
        repository: any Repository, undo: UndoCoordinator, status: StatusModel, projects: ProjectsModel,
        team: TeamModel? = nil, calendar: Calendar? = nil,
        calendars: CalendarProvider = .system
    ) {
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.team = team
        self.calendars = calendar.map { .fixed($0) } ?? calendars
    }

    /// Today's badge (the sidebar's and the tab's Today count): the open tasks Today lists,
    /// so the tasks assigned to someone else count only while "Show tasks assigned to
    /// others" is on, as the app icon badge (owner decision of 2026-12-11, issue #334).
    /// Upstream's sidebar count leaves them out whatever the switch says
    /// (web/src/lib/sidebarCounts.ts v1.15.0).
    public var badgeCount: Int { buckets.count }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: buckets.isEmpty, status: status.status)
    }

    /// Every task in display order (Overdue, the day, This Evening), for scroll positions.
    public var tasks: [TaskItem] { shown.tasks }

    /// The groups the list shows, in ``TodayGroup`` order (Overdue, the day, This
    /// Evening), each with its tasks; groups without tasks are left out.
    public var sections: [TodaySection] { shown.sections }

    /// What the list shows of one state of ``ordered``, for the team's switch at the time.
    private struct Shown {
        struct Key: Equatable {
            var revision: Int
            var hidesOthersTasksFor: UserID?
        }

        var key: Key
        var buckets: TodayBuckets
        var tasks: [TaskItem]
        var sections: [TodaySection]

        init(key: Key, buckets: TodayBuckets) {
            self.key = key
            self.buckets = buckets
            tasks = buckets.all
            sections = TodayGroup.allCases.compactMap { group in
                let tasks = buckets[group]
                return tasks.isEmpty ? nil : TodaySection(group: group, tasks: tasks)
            }
        }
    }

    /// The groups as shown, worked out once per state of the list and of the team's switch
    /// (audit C-7): a body reads them many times (the sections, the badge, the phase, each
    /// row's place), and leaving out others' tasks goes through every task. ``show()`` makes
    /// a new state; the switch, or the user it filters for, makes another key.
    private var shown: Shown {
        // Read also when stored, so that a view that reads follows the list.
        _ = ordered
        let key = Shown.Key(revision: orderedRevision, hidesOthersTasksFor: team?.hidesOthersTasksFor)
        if let storedShown, storedShown.key == key { return storedShown }
        let shown = Shown(key: key, buckets: team?.visible(ordered) ?? ordered)
        storedShown = shown
        shownComputations += 1
        return shown
    }

    /// Names the state of ``ordered``: another value after every ``show()``, so that what is
    /// worked out from the sections can be kept until then (``TaskLists/todayOutline``). Read,
    /// it follows the list as ``sections`` does. The team's switch is not in it.
    var revision: Int {
        _ = ordered
        return orderedRevision
    }

    /// The tasks of one group, in list order.
    public func tasks(in group: TodayGroup) -> [TaskItem] { buckets[group] }

    /// The rows that take part in the day order, in list order: the day's tasks and This
    /// Evening, not Overdue ("Earlier and Blocked keep their order", upstream
    /// docs/arrange-built-in-views.md v1.15.0).
    public var dayOrderRows: [TaskItem] { buckets.today + buckets.evening }

    /// The rows `task` moves among by hand, in list order, itself included: its group
    /// (the day's tasks or This Evening) or, with day parts on, the tasks of its group in
    /// the same part of the day ("It moves within its group", same document; a keyboard
    /// step stops at the group's edge). `nil` for a task in Overdue or not in Today.
    public func dayOrderGroup(of task: TaskItem) -> [TaskItem]? {
        dayOrderIndex.group(of: task.id)
    }

    /// The place `step` takes `task` to among its ``dayOrderGroup(of:)``, `nil` when it
    /// stays.
    func dayOrderPlacement(of task: TaskItem, _ step: ManualOrder.Step) -> DayOrder.Placement? {
        dayOrderIndex.placement(of: task.id, step)
    }

    /// One index per list state: ``show()`` drops it, and so do others' tasks shown or
    /// hidden and another time zone.
    private var dayOrderIndex: DayOrderIndex {
        // Read also when the index is there, so that a row that asks follows the list.
        _ = ordered
        let conditions = DayOrderIndex.Conditions(
            hidesOthersTasksFor: team?.hidesOthersTasksFor,
            dayPartTimeZone: usesDayParts ? calendar.timeZone.identifier : nil)
        if let storedDayOrderIndex, storedDayOrderIndex.conditions == conditions { return storedDayOrderIndex }
        let buckets = buckets
        let index = DayOrderIndex(
            runs: dayOrderRuns(buckets.today) + dayOrderRuns(buckets.evening), conditions: conditions)
        storedDayOrderIndex = index
        return index
    }

    /// Observes Today, the day parts setting and the day order until the calling task is
    /// cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeDayParts() }
            group.addTask { await self.observeDayOrder() }
            group.addTask { await self.observeToday() }
            group.addTask { await self.observeCalendar() }
        }
    }

    /// Another time zone can change the order without changing the buckets, which the
    /// repository then does not send again.
    private func observeCalendar() async {
        for await _ in calendars.changes() { show() }
    }

    private func observeDayOrder() async {
        for await settings in repository.dayOrder() {
            dayOrder = settings
            show()
        }
    }

    private func observeDayParts() async {
        for await on in repository.groupsTodayByDayPart() {
            usesDayParts = on
            show()
        }
    }

    private func observeToday() async {
        for await buckets in repository.todayRows() {
            latest = buckets
            show()
            hasLoaded = true
        }
    }

    private func show() {
        var shown = usesDayParts ? latest.orderedByDayPart(calendar: calendar) : latest
        shown.today = arranged(shown.today)
        shown.evening = arranged(shown.evening)
        ordered = shown
        orderedRevision += 1
        storedDayOrderIndex = nil
    }

    /// `rows` (in the due order) in the account's order, each run of
    /// ``dayOrderRuns(_:)`` by itself.
    private func arranged(_ rows: [TaskItem]) -> [TaskItem] {
        dayOrderRuns(rows).flatMap { DayOrder.sorted($0, by: dayOrder) }
    }

    /// `rows` split where the day order stops: all of them as one run, or with day parts
    /// on one run per stretch of rows in the same part of the day.
    private func dayOrderRuns(_ rows: [TaskItem]) -> [[TaskItem]] {
        guard usesDayParts else { return rows.isEmpty ? [] : [rows] }
        var runs: [[TaskItem]] = []
        var last: PartOfDay?
        for task in rows {
            let placed = task.placedPartOfDay(calendar: calendar)
            if !runs.isEmpty, placed == last {
                runs[runs.count - 1].append(task)
            } else {
                runs.append([task])
            }
            last = placed
        }
        return runs
    }

    /// Completes the task (or reopens it) with undo toast. The completion haptic plays
    /// once the completion is stored (issue #36); the row's filled circle plays none.
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }
}

extension TodayBuckets {
    /// The tasks of `group`, in list order.
    fileprivate subscript(group: TodayGroup) -> [TaskItem] {
        switch group {
        case .overdue: overdue
        case .today: today
        case .evening: evening
        }
    }
}

/// The Inbox destination: open tasks without a project and without a plan.
@Observable
@MainActor
public final class InboxModel {
    /// The latest Inbox tasks, in list order.
    public private(set) var tasks: [TaskItem] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false

    public let undo: UndoCoordinator
    public let status: StatusModel
    @ObservationIgnored private let repository: any Repository
    /// The latest outline, with the window's subtasks it was worked out for (``outline(in:)``).
    /// One value: a new state replaces it, and new ``tasks`` drop it at once.
    @ObservationIgnored private var storedOutline: (tree: TaskTree, branches: Int, outline: Outline)?
    /// For tests: how often ``outline(in:)`` was worked out.
    @ObservationIgnored private(set) var outlineBuilds = 0
    /// ``headingOrder`` of these ``tasks``, once a row has asked; new ``tasks`` drop it at once.
    @ObservationIgnored private var storedHeadingOrder: HeadingOrder?
    /// For tests: how often ``headingOrder`` was worked out.
    @ObservationIgnored private(set) var headingOrderBuilds = 0

    public init(repository: any Repository, undo: UndoCoordinator, status: StatusModel) {
        self.repository = repository
        self.undo = undo
        self.status = status
    }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: tasks.isEmpty, status: status.status)
    }

    /// The Inbox as one window shows it, the open subtasks under their tasks.
    public struct Outline {
        /// The rows in display order.
        public let rows: [TaskTree.Row]
        /// The task of each of ``rows``.
        public let tasks: [TaskItem]

        fileprivate init(rows: [TaskTree.Row]) {
            self.rows = rows
            tasks = rows.map(\.task)
        }
    }

    /// The rows of ``tasks`` with the subtasks the window of `tree` has open
    /// (``TaskTree/rows(_:reserving:team:expandingAll:)``). The same value until ``tasks``, or the
    /// window's subtasks or open branches change: a screen pass asks for it several times.
    public func outline(in tree: TaskTree) -> Outline {
        // Read also when the value is there, so that whoever asks follows what it shows.
        let tasks = tasks
        let branches = tree.revision
        if let storedOutline, storedOutline.tree === tree, storedOutline.branches == branches {
            return storedOutline.outline
        }
        let outline = Outline(rows: tree.rows(tasks))
        storedOutline = (tree, branches, outline)
        outlineBuilds += 1
        return outline
    }

    /// ``tasks`` as Move Up and Move Down order them: every row on screen asks, each time it is
    /// built. The same value until ``tasks`` change. The Inbox is one heading, also for a task
    /// that still names a section.
    public var headingOrder: HeadingOrder {
        // Read also when the value is there, so that whoever asks follows the rows.
        let tasks = tasks
        if let storedHeadingOrder { return storedHeadingOrder }
        let order = HeadingOrder(tasks)
        storedHeadingOrder = order
        headingOrderBuilds += 1
        return order
    }

    /// Observes the Inbox until the calling task is cancelled.
    public func run() async {
        for await tasks in repository.inboxRows() {
            self.tasks = tasks
            // After the tasks, and before anything else tells a reader of them.
            storedOutline = nil
            storedHeadingOrder = nil
            hasLoaded = true
        }
    }

    /// Completes the task (or reopens it) with undo toast. The completion haptic plays
    /// once the completion is stored (issue #36); the row's filled circle plays none.
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }
}

/// One project's open tasks.
@Observable
@MainActor
public final class ProjectModel {
    public let projectID: ProjectID
    /// The latest open tasks of the project, in list order.
    public private(set) var tasks: [TaskItem] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    /// The account's team: whether the project is shared and the user may only view it.
    public let team: TeamModel?
    @ObservationIgnored private let repository: any Repository

    public init(
        projectID: ProjectID,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        team: TeamModel? = nil
    ) {
        self.projectID = projectID
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.team = team
    }

    /// `true` when the project is shared: a people symbol next to its name (issue #159).
    public var isShared: Bool { team?.isShared(projectID) ?? false }

    /// `true` when the user may only view the project (a viewer, issue #159): the screen
    /// says "You can view this project" and has no add field, no edit controls and no
    /// reordering.
    public var isReadOnly: Bool { team?.isReadOnly(projectID) ?? false }

    /// `true` when the project is archived (issue #418): read-only as for a viewer, with a
    /// note that says so.
    public var isArchived: Bool { project?.isArchived ?? false }

    /// The project, `nil` while unknown or after it was deleted.
    public var project: Project? { projects.project(projectID) }

    /// `true` when the project list has loaded and this project isn't in it (deleted
    /// elsewhere, or a restored route that no longer exists).
    public var isMissing: Bool { projects.hasLoaded && project == nil }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: tasks.isEmpty, status: status.status)
    }

    /// Observes the project's tasks until the calling task is cancelled.
    public func run() async {
        for await tasks in repository.projectRows(projectID) {
            self.tasks = tasks
            hasLoaded = true
        }
    }

    /// Completes the task (or reopens it) with undo toast. The completion haptic plays
    /// once the completion is stored (issue #36); the row's filled circle plays none.
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }
}
