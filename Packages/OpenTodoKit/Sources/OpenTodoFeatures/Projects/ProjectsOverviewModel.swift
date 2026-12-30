import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Projects tab: projects with their open counts and sub-projects (two levels,
/// ``ProjectOutline``), then the labels with the number of open tasks carrying each.
///
/// Projects and counts come from the window's shared models (``ProjectsModel``,
/// ``OpenCountsModel``), which ``TaskLists/run()`` already observes; this model observes
/// the labels and their counts itself, while the screen is shown.
@Observable
@MainActor
public final class ProjectsOverviewModel {
    /// All labels that are not deleted, in list order.
    public private(set) var labels: [TaskLabel] = []
    /// `true` once the first label snapshot has arrived.
    public private(set) var hasLoadedLabels = false

    public let projects: ProjectsModel
    public let counts: OpenCountsModel
    public let status: StatusModel
    @ObservationIgnored private let repository: any Repository
    /// Open tasks per label; a label is missing until its count is known.
    private var labelCounts: [LabelID: Int] = [:]

    public init(repository: any Repository, projects: ProjectsModel, counts: OpenCountsModel, status: StatusModel) {
        self.repository = repository
        self.projects = projects
        self.counts = counts
        self.status = status
    }

    /// The Projects list: top-level projects with their direct sub-projects.
    public var items: [ProjectListItem] {
        ProjectOutline.items(projects: projects.projects, counts: counts.counts)
    }

    /// The Archived section below the projects (issue #418): the archived projects by
    /// name. The screens show it collapsed until the user opens it.
    public var archivedItems: [ProjectListItem] {
        ProjectOutline.archived(projects: projects.projects, counts: counts.counts)
    }

    /// The open tasks carrying `id`, `nil` until known.
    public func labelCount(for id: LabelID) -> Int? {
        labelCounts[id]
    }

    /// The parent's name of a sub-project, for VoiceOver's hint.
    public func parentName(of project: Project) -> String? {
        projects.name(for: project.parentID)
    }

    /// `true` once everything a list of this model lays out has arrived: the projects,
    /// their open counts with the completed history behind the progress rings, the labels
    /// and every label's count. Until then rows, rings and counts still come in one after
    /// the other, in an order that differs from run to run.
    public var hasLoadedEverything: Bool {
        projects.hasLoaded && counts.counts.completedProjects != nil && hasLoadedLabels
            && labels.allSatisfy { labelCounts[$0.id] != nil }
    }

    /// Loading until the projects have arrived; empty only without projects and labels.
    public var phase: ListPhase {
        ListPhase(
            hasLoaded: projects.hasLoaded,
            isEmpty: projects.projects.isEmpty && labels.isEmpty,
            status: status.status)
    }

    /// Row IDs in display order (projects, their sub-projects, labels), for the scroll
    /// position.
    public var rowIDs: [String] {
        items.flatMap { [$0] + $0.children }.map(\.id.rawValue) + labels.map(\.id.rawValue)
    }

    /// Observes the labels and their counts until the calling task is cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeLabels() }
            group.addTask { await self.observeLabelCounts() }
        }
    }

    private func observeLabels() async {
        for await labels in repository.labels() {
            self.labels = labels
            hasLoadedLabels = true
        }
    }

    /// One observation for all labels (``Repository/labelCounts()``).
    private func observeLabelCounts() async {
        for await counts in repository.labelCounts() where counts != labelCounts {
            labelCounts = counts
        }
    }
}

/// One project's screen: its open tasks under section headings ("No section" first,
/// each heading with its count), sorted as the "…" menu says, and its sub-projects at
/// every depth (the Projects list shows two levels only).
///
/// The sorted headings (``sections``, ``tasks``, ``taskIDs``) and the rows a window shows
/// under them (``outline(in:)``) are worked out once per state and kept until something they
/// depend on changes. A pass of a screen's body reads them for every heading and every row
/// on screen, and used to sort all tasks again each time.
@Observable
@MainActor
public final class ProjectSectionsModel {
    public let projectID: ProjectID
    /// The latest groups from `Repository.groupedProject(_:)`.
    public private(set) var groups: [SectionGroup] = []
    /// `true` once the first snapshot has arrived.
    public private(set) var hasLoaded = false
    /// The order of tasks inside each heading. Not stored; starts at manual order.
    public var sort: ProjectTaskSort = .manual

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    public let counts: OpenCountsModel
    @ObservationIgnored private let repository: any Repository
    @ObservationIgnored private let calendars: CalendarProvider
    /// Counts the changes of the user's calendar and time zone, so that a screen in the order by
    /// date follows them: every one while ``run()`` observes them, and once when it starts again
    /// in another time zone.
    private var calendarChanges = 0
    /// The time zones the order by date was read in since ``calendarChanges`` last counted: a
    /// screen may still show any of them.
    @ObservationIgnored private var shownTimeZones: Set<String> = []

    /// - Parameter calendars: The user's calendar: the order by date places a due time with a
    ///   time zone on a day in the user's zone, again when that changes.
    public init(
        projectID: ProjectID,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        counts: OpenCountsModel,
        calendars: CalendarProvider = .system
    ) {
        self.projectID = projectID
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.counts = counts
        self.calendars = calendars
    }

    /// The project, `nil` while unknown or after it was deleted.
    public var project: Project? { projects.project(projectID) }

    /// `true` when the project list has loaded and this project isn't in it.
    public var isMissing: Bool { projects.hasLoaded && project == nil }

    /// The headings with their tasks, in the current sort order.
    public var sections: [ProjectSectionItem] { layout.sections }

    /// The tasks under every heading, folded ones included, in display order.
    public var tasks: [TaskItem] { layout.tasks }

    /// The IDs of ``tasks``: what a heading's outline keeps out of its rows, because the
    /// task has its own place under another heading (``TaskTree/rows(_:reserving:team:expandingAll:)``).
    public var taskIDs: Set<TaskID> { layout.taskIDs }

    /// Folding belongs to this project in this window. It never changes server order.
    private var folded: Set<SectionID?> = []

    public func isExpanded(_ item: ProjectSectionItem) -> Bool {
        !item.showsHeading || !folded.contains(item.section?.id)
    }

    public func toggle(_ item: ProjectSectionItem) {
        guard item.showsHeading else { return }
        if !folded.insert(item.section?.id).inserted { folded.remove(item.section?.id) }
    }

    /// The rows on screen, in display order: ``outline(in:)`` without its headings.
    public func visibleTasks(in tree: TaskTree) -> [TaskItem] { outline(in: tree).tasks }

    /// The rows under each heading, by its section, as the window of `tree` shows them: the
    /// heading's tasks with the subtasks the window has open, none under a folded heading.
    /// The rows on screen, the selection, the scroll position and the Mac's ← and → all take
    /// this one order (``DayOutline``, as for Today and Upcoming).
    ///
    /// The same value until ``sections``, the folded headings, or the window's subtasks or
    /// open branches change.
    public func outline(in tree: TaskTree) -> DayOutline<SectionID?> {
        // Read also when the value is there, so that whoever asks follows what it shows.
        let layout = layout
        let key = OutlineKey(layout: layoutBuilds, folded: folded, branches: tree.revision)
        if let storedOutline, storedOutline.key == key, storedOutline.tree === tree { return storedOutline.outline }
        let outline = DayOutline(
            layout.sections.map { item in
                // Keep hidden rows reserved so expanding a parent cannot pull in a folded child.
                DayOutline.Section(
                    group: item.section?.id, tasks: item.tasks,
                    rows: isExpanded(item) ? tree.rows(item.tasks, reserving: layout.taskIDs) : [])
            })
        storedOutline = (key, tree, outline)
        outlineBuilds += 1
        return outline
    }

    /// The tasks of `item`, one of ``sections``, by the heading Move Up and Move Down keep them
    /// in, for all rows on screen. The same value until these tasks change: a change under one
    /// heading leaves the rows of the others as they are.
    public func headingOrders(of item: ProjectSectionItem) -> HeadingOrders {
        // Read also when the value is there, so that whoever asks follows the rows.
        let layout = layout
        if storedHeadingOrders.layout != layoutBuilds {
            // Look up each cached order once, even when the project has hundreds of sections.
            var unchanged: [SectionID?: HeadingOrders] = [:]
            for item in layout.sections {
                let id = item.section?.id
                if let orders = storedHeadingOrders.orders[id], item.tasks == orders.all.rows {
                    unchanged[id] = orders
                }
            }
            storedHeadingOrders = (layoutBuilds, unchanged)
        }
        let section = item.section?.id
        if let orders = storedHeadingOrders.orders[section] { return orders }
        let orders = HeadingOrders(layout.sections.first { $0.section?.id == section }?.tasks ?? [])
        storedHeadingOrders.orders[section] = orders
        headingOrderBuilds += 1
        return orders
    }

    // MARK: - Once per state

    /// What the order of the tasks depends on. Today's date is not part of it: the date order
    /// compares due dates with each other only.
    private struct LayoutKey: Equatable {
        /// The state of ``groups``: the project's tasks, their fields and its sections.
        var groups: Int
        var sort: ProjectTaskSort
        /// The time zone that places zoned dues on a day, for ``ProjectTaskSort/date`` only. The
        /// kind of calendar doesn't matter: dues are compared as Gregorian days (``Due/local(in:)``).
        /// The name and not the `TimeZone`: one that follows the device equals itself after a change.
        var timeZone: String?
    }

    /// The headings in one state, with what the screens read of all of them together.
    private struct Layout {
        let key: LayoutKey
        let sections: [ProjectSectionItem]
        let tasks: [TaskItem]
        let taskIDs: Set<TaskID>

        init(key: LayoutKey, sections: [ProjectSectionItem]) {
            self.key = key
            self.sections = sections
            tasks = sections.flatMap(\.tasks)
            taskIDs = Set(tasks.lazy.map(\.id))
        }
    }

    /// What the rows on screen depend on besides the window's ``TaskTree`` itself.
    private struct OutlineKey: Equatable {
        /// The layout, by ``layoutBuilds``.
        var layout: Int
        var folded: Set<SectionID?>
        /// ``TaskTree/revision``: the subtasks and the open branches.
        var branches: Int
    }

    /// Counts the states of ``groups``.
    @ObservationIgnored private var groupsRevision = 0
    @ObservationIgnored private var storedLayout: Layout?
    @ObservationIgnored private var storedOutline: (key: OutlineKey, tree: TaskTree, outline: DayOutline<SectionID?>)?
    /// ``headingOrders(of:)`` of the headings asked for, in the layout that ``layoutBuilds`` names.
    @ObservationIgnored private var storedHeadingOrders: (layout: Int, orders: [SectionID?: HeadingOrders]) = (0, [:])
    /// How often the headings were sorted. It names the stored layout, and the tests check
    /// that reading builds nothing.
    @ObservationIgnored private(set) var layoutBuilds = 0
    /// For tests: how often ``outline(in:)`` was worked out.
    @ObservationIgnored private(set) var outlineBuilds = 0
    /// For tests: how often ``headingOrders(of:)`` was worked out.
    @ObservationIgnored private(set) var headingOrderBuilds = 0

    /// One value per state. A single one is kept: a new state replaces it, and it goes away
    /// with the model, which belongs to one project of one repository in one window.
    private var layout: Layout {
        // Read also when the value is there, so that whoever asks follows the rows.
        let groups = groups
        var key = LayoutKey(groups: groupsRevision, sort: sort)
        // Read once, so that one order never mixes two time zones.
        let calendar = calendars.current
        if sort == .date {
            _ = calendarChanges
            let timeZone = calendar.timeZone.identifier
            shownTimeZones.insert(timeZone)
            key.timeZone = timeZone
        }
        if let storedLayout, storedLayout.key == key { return storedLayout }
        let layout = Layout(key: key, sections: ProjectSectionLayout.items(groups, sort: sort, calendar: calendar))
        storedLayout = layout
        layoutBuilds += 1
        return layout
    }

    /// The project's sub-projects at every depth, with their depth below it.
    public var subprojects: [ProjectListItem] {
        ProjectOutline.subprojects(of: projectID, projects: projects.projects, counts: counts.counts)
    }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: groups.isEmpty && subprojects.isEmpty, status: status.status)
    }

    /// Observes the project's grouped tasks and the user's time zone until the calling task is
    /// cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeGroups() }
            group.addTask { await self.observeCalendar() }
        }
    }

    /// On iPhone a task opened from the project covers its screen, which observes nothing until the
    /// user goes back. The repository then sends the same tasks, and an equal value tells no one:
    /// a time zone that changed meanwhile is counted here.
    private func observeCalendar() async {
        // Before the time zone is read, so that no change falls between the two.
        let changes = calendars.changes()
        let timeZone = calendars.current.timeZone.identifier
        if shownTimeZones.contains(where: { $0 != timeZone }) { countCalendarChange() }
        for await _ in changes { countCalendarChange() }
    }

    private func countCalendarChange() {
        shownTimeZones.removeAll()
        calendarChanges &+= 1
    }

    private func observeGroups() async {
        for await groups in repository.groupedProjectRows(projectID) {
            self.groups = groups
            // After the groups are the new ones, so that no order of the old ones counts as theirs.
            groupsRevision &+= 1
            hasLoaded = true
        }
    }

    /// Completes the task (or reopens it) with undo toast. The completion haptic plays
    /// once the completion is stored (issue #36); the row's filled circle plays none.
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }
}

/// One label's screen: the open tasks carrying it, in list order.
@Observable
@MainActor
public final class LabelTasksModel {
    public let labelID: LabelID
    /// The latest open tasks with the label.
    public private(set) var tasks: [TaskItem] = []
    /// `true` once the first task snapshot has arrived.
    public private(set) var hasLoaded = false
    /// The label, `nil` while unknown or after it was deleted.
    public private(set) var label: TaskLabel?
    /// `true` once the first label snapshot has arrived.
    public private(set) var hasLoadedLabels = false

    public let undo: UndoCoordinator
    public let status: StatusModel
    public let projects: ProjectsModel
    @ObservationIgnored private let repository: any Repository

    public init(
        labelID: LabelID,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel
    ) {
        self.labelID = labelID
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
    }

    /// `true` when the labels have loaded and this one isn't among them (deleted on
    /// another device).
    public var isMissing: Bool { hasLoadedLabels && label == nil }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: tasks.isEmpty, status: status.status)
    }

    /// Observes the label and its tasks until the calling task is cancelled.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeTasks() }
            group.addTask { await self.observeLabel() }
        }
    }

    private func observeTasks() async {
        for await tasks in repository.labelRows(labelID) {
            self.tasks = tasks
            hasLoaded = true
        }
    }

    private func observeLabel() async {
        for await labels in repository.labels() {
            label = labels.first { $0.id == labelID }
            hasLoadedLabels = true
        }
    }

    /// Completes the task (or reopens it) with undo toast. The completion haptic plays
    /// once the completion is stored (issue #36); the row's filled circle plays none.
    public func toggleCompletion(of task: TaskItem) async {
        await undo.toggleCompletion(of: task, playsFeedback: true)
    }
}

extension TaskLists {
    /// A model for the Projects tab.
    public func projectsOverviewModel() -> ProjectsOverviewModel {
        ProjectsOverviewModel(repository: repository, projects: projects, counts: counts, status: status)
    }

    /// A model for one project's screen with its sections. `calendar` pins one calendar
    /// (tests); `nil` follows the window's.
    public func projectSectionsModel(_ id: ProjectID, calendar: Calendar? = nil) -> ProjectSectionsModel {
        ProjectSectionsModel(
            projectID: id, repository: repository, undo: undo, status: status, projects: projects, counts: counts,
            calendars: calendar.map { .fixed($0) } ?? calendars)
    }

    /// A model for one label's screen.
    public func labelTasksModel(_ id: LabelID) -> LabelTasksModel {
        LabelTasksModel(labelID: id, repository: repository, undo: undo, status: status, projects: projects)
    }
}
