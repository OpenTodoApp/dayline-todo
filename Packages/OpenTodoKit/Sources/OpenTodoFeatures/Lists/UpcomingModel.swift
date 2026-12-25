import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// One day of the Upcoming list: its heading and the open tasks listed that day.
public struct UpcomingSection: Identifiable, Hashable, Sendable {
    public var day: CalendarDay
    /// Open tasks listed that day, in ``UpcomingGrouping``'s order (due that day, then
    /// listed by deadline or start day). Empty only for one of the fixed days or for a
    /// day with only calendar events (issue #322).
    public var tasks: [TaskItem]

    public init(day: CalendarDay, tasks: [TaskItem]) {
        self.day = day
        self.tasks = tasks
    }

    public var id: CalendarDay { day }
}

/// Which days the Upcoming list shows (docs/ux-concept.md §3.2, "Upcoming"): the
/// seven days after today always, free days included ("Nothing planned"); later days
/// only when they have tasks or, with calendar events on, events (issue #322). Pure, so it is tested on Linux. Which tasks a day holds,
/// and in what order, is ``UpcomingGrouping``'s (through ``Repository/upcoming()``);
/// this only adds the free days.
public enum UpcomingSchedule {
    /// How many days after today are always listed, and shown in the week strip.
    public static let fixedDayCount = 7

    /// The fixed days: tomorrow and the six days after it.
    public static func fixedDays(after today: CalendarDay) -> [CalendarDay] {
        (1...fixedDayCount).map { today.adding(days: $0) }
    }

    /// The sections for the repository's `days` (``Repository/upcoming()``), earliest
    /// first. A day the repository lists is never dropped, even one outside the
    /// expected range (for example around midnight, before `today` moves on).
    public static func sections(for days: [UpcomingDay], today: CalendarDay) -> [UpcomingSection] {
        var byDay: [CalendarDay: [TaskItem]] = [:]
        for day in fixedDays(after: today) {
            byDay[day] = []
        }
        for day in days {
            byDay[day.day, default: []].append(contentsOf: day.tasks)
        }
        return byDay.keys.sorted().map { UpcomingSection(day: $0, tasks: byDay[$0] ?? []) }
    }

    /// `sections` with a section for each of `eventDays` that has none (issue #322): a
    /// later day with only calendar events gets its heading and its events, as in Things.
    /// Days on or before today are left out (Today lists those); the week strip still
    /// counts tasks only (``UpcomingModel/stripDays``).
    public static func sections(
        _ sections: [UpcomingSection], addingEventDays eventDays: [CalendarDay], today: CalendarDay
    ) -> [UpcomingSection] {
        let listed = Set(sections.map(\.day))
        let added = Set(eventDays.filter { today < $0 && !listed.contains($0) })
        guard !added.isEmpty else { return sections }
        return (sections + added.map { UpcomingSection(day: $0, tasks: []) }).sorted { $0.day < $1.day }
    }

    /// How a day's heading names it (issue #62: "Tomorrow", weekday names, then
    /// dates).
    public static func title(for day: CalendarDay, today: CalendarDay) -> UpcomingDayTitle {
        if day == today.adding(days: 1) { return .tomorrow }
        if today < day, day <= today.adding(days: fixedDayCount) { return .weekday }
        return .date(showsYear: day.year != today.year)
    }
}

/// How an Upcoming day heading names its day.
public enum UpcomingDayTitle: Hashable, Sendable {
    /// The day after today: "Tomorrow".
    case tomorrow
    /// The other days of the fixed week: the weekday name ("Friday"). Within a week
    /// of today a weekday name is unambiguous.
    case weekday
    /// Later days, and a day that is not after today (around midnight): the date
    /// ("21 March"), with the year when it differs from today's.
    case date(showsYear: Bool)
}

/// A day in the Upcoming week strip, with the number of open tasks listed that day.
public struct UpcomingStripDay: Identifiable, Hashable, Sendable {
    public var day: CalendarDay
    public var taskCount: Int

    public init(day: CalendarDay, taskCount: Int) {
        self.day = day
        self.taskCount = taskCount
    }

    public var id: CalendarDay { day }

    /// The days of `days` that begin another month than the day before them: where the
    /// week strip names the month, so a week that crosses into a new month says so ("Apr"
    /// above the 1st). The first day never does; the screen's subtitle names its month.
    /// Empty for a week within one month (design review U-1).
    public static func monthStarts(_ days: [CalendarDay]) -> Set<CalendarDay> {
        var starts: Set<CalendarDay> = []
        for (previous, day) in zip(days, days.dropFirst())
        where day.month != previous.month || day.year != previous.year {
            starts.insert(day)
        }
        return starts
    }
}

/// The Upcoming destination: open tasks listed after today, grouped by day, with the
/// week strip's selection, then the **Planned** part: tasks planned by a time sector and
/// no date, under upstream's groups (``planned``, issue #188). The selected day is also
/// where Quick Add captures from Upcoming (docs/design.md, "Capture": "Upcoming day (that
/// day)").
@Observable
@MainActor
public final class UpcomingModel {
    /// The latest days from the repository; only days with tasks. Tasks assigned to someone
    /// else are left out unless "Show tasks assigned to others" is on (issue #159).
    public var days: [UpcomingDay] { derived.days }
    /// The days in display order, others' tasks included.
    private var allDays: [UpcomingDay] = []
    /// The planned part (issue #188): the open tasks with a time sector and no due date
    /// (``Repository/planned()``), grouped relative to ``today`` and the account's week
    /// start (``SectorPlan/groups(for:today:firstWeekday:)``): Carried over, This week,
    /// Next week, This month, Next month, This quarter, Next quarter, Later; empty groups
    /// left out. Shown whether or not the account has time sectors on.
    ///
    /// A task one of ``days`` already lists (a sector and a deadline after today: listed
    /// on its deadline day, ``UpcomingGrouping``) is left out here, so each task has one
    /// row on the screen; its row there shows the sector too. Tasks assigned to someone else
    /// are left out as in ``days``.
    public var planned: [SectorPlanGroup] { derived.planned }
    /// The account's first day of the week (`user_prefs.week_start`), which "This week"
    /// and "Next week" count from; ``WeekStart/system`` until it is read.
    public private(set) var weekStart = WeekStart.system
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    /// Today in the user's calendar, as of the latest snapshot or day change: the account's
    /// day, which begins at its day start (``dayStartMinutes``), as the repository's lists
    /// count it (``Repository/dayContexts(calendars:now:)``).
    public private(set) var today: CalendarDay
    /// The account's day start (``Repository/dayStartMinutes``) as of the latest snapshot,
    /// in minutes after midnight. The app hands it to task rows and due labels
    /// (`EnvironmentValues.accountDayStartMinutes`), so a row's "Today" is this list's.
    public private(set) var dayStartMinutes = 0
    /// The day the week strip marks: the one tapped last, or the first one on screen.
    /// `nil` (or a day that has passed) means the first fixed day, tomorrow.
    public var selectedDay: CalendarDay?
    /// `true` while the selection follows the first day on screen. Off after a day
    /// was picked (``select(_:)``) until the user drags the list
    /// (``userDidScroll()``), so neither the scroll to the picked day nor a picked
    /// day that can't reach the top moves the mark elsewhere.
    public private(set) var followsScroll = true

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    /// The account's team, for the tasks assigned to others; `nil` shows every task.
    public let team: TeamModel?
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let calendars: CalendarProvider
    /// The account's day (``DayContext``) on the model's clock and calendar.
    @ObservationIgnored private let dayContexts: DayContextSource
    /// The current calendar for list sections and drops on a day.
    var calendar: Calendar { calendars.current }
    /// `true` while the account has day parts on (`user_prefs.day_parts`).
    @ObservationIgnored private var usesDayParts = false
    /// The account's day order as Upcoming reads it (issue #390): `upcoming_sort_by`,
    /// `upcoming_sort_dir` and the list Today and Upcoming share (`today_manual_order`,
    /// ``DayOrderSettings/page(_:)``).
    public private(set) var dayOrder = DayOrderSettings.none
    /// The repository's latest days, before the order by part of the day.
    @ObservationIgnored private var latest: [UpcomingDay] = []
    /// The day order's places in the rows as shown, built on first use (``dayOrderIndex``).
    @ObservationIgnored private var storedDayOrderIndex: DayOrderIndex?
    /// What the screen shows of the latest rows, built on first use (``derived``).
    @ObservationIgnored private var storedDerived: Derived?
    /// How often ``derived`` was built: the tests check that reading builds nothing.
    @ObservationIgnored private(set) var derivedBuildCount = 0
    /// The repository's latest planned tasks, before grouping. Observed: a change of the
    /// planned tasks alone leaves ``allDays`` as it is, and an equal value tells no one.
    private var latestPlanned: [TaskItem] = []
    /// Counts the states of ``allDays``: ``show()`` makes a new one.
    @ObservationIgnored private var listRevision = 0
    /// The listed IDs and the planned tasks of one state of the list, built on first use
    /// (``listing``).
    @ObservationIgnored private var storedListing: Listing?
    /// For tests: how often ``listedIDs`` was worked out.
    @ObservationIgnored private(set) var listedIDsBuilds = 0

    public init(
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        team: TeamModel? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar? = nil,
        calendars: CalendarProvider = .system
    ) {
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.team = team
        self.calendars = calendar.map { .fixed($0) } ?? calendars
        dayContexts = repository.dayContexts(calendars: self.calendars, now: now)
        let context = dayContexts.current
        dayStartMinutes = context.dayStartMinutes
        today = context.today
    }

    /// Placeholders, unavailable, empty (no upcoming and no planned task at all) or
    /// content.
    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: days.isEmpty && planned.isEmpty, status: status.status)
    }

    /// The viewer's first day of the week in `Calendar` numbering (1 Sunday … 7 Saturday):
    /// ``weekStart`` in the user's calendar. Task rows name a sector with it.
    public var firstWeekday: Int {
        weekStart.firstWeekday(in: calendar)
    }

    /// The days the list shows (see ``UpcomingSchedule``).
    public var sections: [UpcomingSection] { derived.sections }

    /// The days the list shows with the later days that list only calendar events
    /// (``UpcomingSchedule/sections(_:addingEventDays:today:)``, issue #322).
    public func sections(addingEventDays eventDays: [CalendarDay]) -> [UpcomingSection] {
        UpcomingSchedule.sections(sections, addingEventDays: eventDays, today: today)
    }

    /// The seven days of the week strip with their task counts.
    public var stripDays: [UpcomingStripDay] { derived.stripDays }

    /// The marked day: ``selectedDay`` while it is still upcoming, else tomorrow.
    public var effectiveSelection: CalendarDay {
        if let selectedDay, today < selectedDay { return selectedDay }
        return today.adding(days: 1)
    }

    /// How the heading of `day` names it (``UpcomingSchedule/title(for:today:)``).
    public func title(for day: CalendarDay) -> UpcomingDayTitle {
        UpcomingSchedule.title(for: day, today: today)
    }

    /// Marks `day`: tapped in the week strip, or Add task under that day. The mark
    /// stays there until the user drags the list.
    public func select(_ day: CalendarDay) {
        selectedDay = day
        followsScroll = false
    }

    /// The user dragged the list: the mark follows the first day on screen again.
    public func userDidScroll() {
        followsScroll = true
    }

    /// The days whose headings are on screen changed. While the mark follows the
    /// scroll, it moves to the earliest of them (the pinned heading).
    public func visibleDaysChanged(_ days: Set<CalendarDay>) {
        guard followsScroll, let first = days.min() else { return }
        selectedDay = first
    }

    /// Every task in display order, for scroll positions and the Mac's selection: the
    /// days, then the planned part (each group's available tasks, then its waiting ones).
    public var tasks: [TaskItem] { derived.tasks }

    /// Observes Upcoming, the planned tasks, the week start, the day parts setting and the
    /// day changes until the calling task is cancelled. While the account has day parts on,
    /// each day is in the due order by part of the day
    /// (``UpcomingDay/orderedByDayPart(calendar:)``, issue #166).
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeDayParts() }
            group.addTask { await self.observeDayOrder() }
            group.addTask { await self.observeWeekStart() }
            group.addTask { await self.observePlanned() }
            group.addTask { await self.observeUpcoming() }
            group.addTask { await self.observeDayChanges() }
        }
    }

    /// Observes only the account's week start and day (``firstWeekday``,
    /// ``dayStartMinutes``, ``today``) until the calling task is cancelled: for a window that
    /// dates a task without showing Upcoming (audit E-7).
    public func runSettings() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeWeekStart() }
            group.addTask { await self.observeDayChanges() }
        }
    }

    /// The day start passes, or the device moves to another time zone, without any change
    /// to the rows (audit C-1): the repository's lists then send nothing new, so ``today``
    /// follows the account's day (``Repository/dayContexts(calendars:now:)``: the
    /// repository's day-change signal and the calendar's changes). With it move the week
    /// strip, the planned groups, the Due today filter, the Today screen's calendar events
    /// and the sun of a finished day, which all read it; another zone also changes the
    /// order by part of the day.
    private func observeDayChanges() async {
        for await context in dayContexts.updates() {
            apply(context)
            show()
        }
    }

    private func observeDayOrder() async {
        for await settings in repository.dayOrder() {
            dayOrder = settings.page(.upcoming)
            show()
        }
    }

    private func observeWeekStart() async {
        for await value in repository.weekStart() {
            weekStart = value
            show()
        }
    }

    private func observePlanned() async {
        for await tasks in repository.plannedRows() {
            refreshToday()
            latestPlanned = tasks
            show()
        }
    }

    private func observeDayParts() async {
        for await on in repository.groupsTodayByDayPart() {
            usesDayParts = on
            show()
        }
    }

    private func observeUpcoming() async {
        for await days in repository.upcomingRows() {
            refreshToday()
            latest = days
            show()
            hasLoaded = true
        }
    }

    /// Reads the account's day now: the day start the repository's lists apply, and today
    /// from it.
    private func refreshToday() {
        apply(dayContexts.current)
    }

    /// Takes the day start and today of `context`, setting only what changed.
    private func apply(_ context: DayContext) {
        if dayStartMinutes != context.dayStartMinutes { dayStartMinutes = context.dayStartMinutes }
        if today != context.today { today = context.today }
    }

    /// What shapes the rows the screen shows besides the rows themselves.
    struct Conditions: Equatable {
        var hidesOthersTasksFor: UserID?
        var today: CalendarDay
        var firstWeekday: Int
    }

    /// One state of what the list shows: the rows and their ``Conditions``.
    struct Revision: Equatable {
        var list: Int
        var conditions: Conditions
    }

    /// Names the state of what the list shows (``derived``, ``listedIDs``): another value after
    /// every change of the rows, of the team's switch, of the day or of the week start, so that
    /// what is worked out from them can be kept until then (``TaskLists/upcomingOutline(showingWaiting:)``).
    /// Read, it follows them as ``sections`` does.
    var revision: Revision {
        _ = (allDays, latestPlanned)
        return Revision(list: listRevision, conditions: conditions)
    }

    private var conditions: Conditions {
        Conditions(hidesOthersTasksFor: team?.hidesOthersTasksFor, today: today, firstWeekday: firstWeekday)
    }

    /// Everything the screen derives from the rows. A body reads several of these, some of
    /// them once per section, so they are built once per state of the list.
    private struct Derived {
        let conditions: Conditions
        let days: [UpcomingDay]
        let planned: [SectorPlanGroup]
        let sections: [UpcomingSection]
        let stripDays: [UpcomingStripDay]
        let tasks: [TaskItem]

        init(days: [UpcomingDay], planned plannedTasks: [TaskItem], conditions: Conditions) {
            self.conditions = conditions
            self.days = days
            planned = SectorPlan.groups(
                for: plannedTasks, today: conditions.today, firstWeekday: conditions.firstWeekday)
            sections = UpcomingSchedule.sections(for: days, today: conditions.today)
            let counts = Dictionary(days.map { ($0.day, $0.tasks.count) }, uniquingKeysWith: +)
            stripDays = UpcomingSchedule.fixedDays(after: conditions.today).map {
                UpcomingStripDay(day: $0, taskCount: counts[$0] ?? 0)
            }
            tasks = days.flatMap(\.tasks) + planned.flatMap { $0.tasks + $0.waiting }
        }
    }

    /// One value per list state: ``show()`` drops it, and so do others' tasks shown or
    /// hidden, a new day and another week start.
    private var derived: Derived {
        // Read also when the value is there, so that whoever asks follows the rows.
        let days = allDays
        _ = latestPlanned
        let conditions = conditions
        if let storedDerived, storedDerived.conditions == conditions { return storedDerived }
        let plannedTasks = listing.plannedTasks
        let value = Derived(
            days: team?.visible(days) ?? days, planned: team?.visible(plannedTasks) ?? plannedTasks,
            conditions: conditions)
        storedDerived = value
        derivedBuildCount += 1
        return value
    }

    /// The tasks Upcoming lists, on a day or in the planned part, others' tasks included: an
    /// outline shows such a task in its own place and not under its parent as well
    /// (``TaskLists/dayRows(_:among:expandingAll:)``). Built once per state of the list, when
    /// first read.
    public var listedIDs: Set<TaskID> { listing.ids }

    /// What Upcoming lists of one state of the list apart from the days' order.
    private struct Listing {
        let list: Int
        /// ``listedIDs``.
        let ids: Set<TaskID>
        /// The planned tasks no day lists, others' tasks included.
        let plannedTasks: [TaskItem]
    }

    /// The listing of the current state, worked out on first use: a window showing another
    /// list does not work it out for every update a sync brings (U6).
    private var listing: Listing {
        // Read also when the value is there, so that whoever asks follows the rows.
        _ = (allDays, latestPlanned)
        if let storedListing, storedListing.list == listRevision { return storedListing }
        var ids = Set<TaskID>()
        for day in latest {
            for task in day.tasks { ids.insert(task.id) }
        }
        let plannedTasks = latestPlanned.filter { !ids.contains($0.id) }
        ids.formUnion(plannedTasks.lazy.map(\.id))
        let value = Listing(list: listRevision, ids: ids, plannedTasks: plannedTasks)
        storedListing = value
        listedIDsBuilds += 1
        return value
    }

    private func show() {
        allDays = (usesDayParts ? latest.map { $0.orderedByDayPart(calendar: calendar) } : latest).map { day in
            var day = day
            day.tasks = dayOrderRuns(day.tasks).flatMap { DayOrder.sorted($0, by: dayOrder) }
            return day
        }
        storedDayOrderIndex = nil
        // Last, once the days are the new ones: the listed IDs, the planned tasks and what is
        // derived from them follow.
        listRevision &+= 1
        storedListing = nil
        storedDerived = nil
    }

    /// The rows that take part in the day order, in list order: the tasks of every day
    /// (issue #390; upstream passes the page's tasks to a move). The planned part has
    /// no day and no order by hand.
    public var dayOrderRows: [TaskItem] { days.flatMap(\.tasks) }

    /// The day that lists `task`, or `nil` for a task of the planned part or not in
    /// Upcoming.
    public func day(listing task: TaskItem) -> CalendarDay? {
        days.first { day in day.tasks.contains { $0.id == task.id } }?.day
    }

    /// The rows `task` moves among by hand, in list order, itself included: "in Upcoming,
    /// within its day, and while day parts are on, within its part of that day" (upstream
    /// OpenSpec builtin-view-options v1.15.0, "Manual order of the day"). `nil` for a task
    /// no day lists.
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
        _ = allDays
        let conditions = DayOrderIndex.Conditions(
            hidesOthersTasksFor: team?.hidesOthersTasksFor,
            dayPartTimeZone: usesDayParts ? calendar.timeZone.identifier : nil)
        if let storedDayOrderIndex, storedDayOrderIndex.conditions == conditions { return storedDayOrderIndex }
        let index = DayOrderIndex(runs: days.flatMap { dayOrderRuns($0.tasks) }, conditions: conditions)
        storedDayOrderIndex = index
        return index
    }

    /// `rows`, one day's tasks, split where the day order stops: all of them as one run,
    /// or with day parts on one run per stretch of rows in the same part of the day (as
    /// ``TodayModel`` splits a group).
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

    /// **Do today** on a planned task (issue #188): due today, and the sector cleared in
    /// the same change ("Drag a task onto a day, press s, or choose **Do today**: it gets
    /// that date and leaves its sector, and **Undo** puts it back", upstream
    /// docs/time-sectors.md v1.15.0). The When choice Today (``WhenPlanner``), one undoable
    /// command with the "Due date changed" toast.
    /// - Returns: `true` when the change was stored (or there was nothing to change).
    @discardableResult
    public func doToday(_ task: TaskItem) async -> Bool {
        let instant = dayContexts.now()
        let context = dayContexts.context(at: instant)
        let planner = WhenPlanner(
            now: instant, calendar: context.calendar, weekStart: weekStart, dayStartMinutes: context.dayStartMinutes)
        guard let command = planner.command(for: task, choice: .today) else { return true }
        return await undo.perform(command, action: .dueChanged)
    }

    /// Completes the task (or reopens it) with undo toast. The completion haptic plays
    /// once the completion is stored (issue #36); the row's filled circle plays none.
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }

    /// The project name a row shows.
    public func projectName(for task: TaskItem) -> String? {
        projects.name(for: task.projectID)
    }
}

/// The open-task counts behind the Inbox and Today tab badges (docs/design.md:
/// "Inbox and Today show their open counts as tab badges"; the Today count includes
/// overdue tasks). Today's counts what Today lists once it has loaded: the tasks assigned
/// to someone else only while the switch shows them (``TodayModel/badgeCount``, issues
/// #159 and #334).
///
/// The project rows of every platform read their open count and progress here, too
/// (``OpenTaskCounts/count(for:)``, ``OpenTaskCounts/progress(for:)``): one query for all
/// projects, never one per row.
@Observable
@MainActor
public final class OpenCountsModel {
    /// The latest counts, zero until the first snapshot.
    public private(set) var counts: OpenTaskCounts = .zero

    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let today: TodayModel?

    /// - Parameter today: The window's Today, for a badge that counts what it lists.
    public init(repository: any Repository, today: TodayModel? = nil) {
        self.repository = repository
        self.today = today
    }

    /// The badge of a destination's tab; 0 shows none.
    public func badge(for destination: Destination) -> Int {
        switch destination {
        case .inbox: counts.inbox
        case .today: today.flatMap { $0.hasLoaded ? $0.badgeCount : nil } ?? counts.today
        case .upcoming, .projects, .search: 0
        }
    }

    /// Observes the counts until the calling task is cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeOpen() }
            group.addTask { await self.observeCompleted() }
        }
    }

    private func observeOpen() async {
        for await var counts in repository.sidebarCounts() {
            // A repository without a stream for them may send both.
            counts.completedProjects = counts.completedProjects ?? self.counts.completedProjects
            self.counts = counts
        }
    }

    private func observeCompleted() async {
        for await completed in repository.completedTaskCounts() {
            counts.completedProjects = completed
        }
    }
}
