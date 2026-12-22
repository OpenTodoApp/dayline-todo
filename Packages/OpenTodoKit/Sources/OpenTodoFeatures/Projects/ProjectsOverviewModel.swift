import Foundation
import Observation
import OpenTodoModel
import OpenTodoRepository

/// The Projects tab: projects with their open counts and sub-projects (two levels,
/// ``ProjectOutline``), then the labels with the number of open tasks carrying each.
///
/// Projects and counts come from the window's shared models (``ProjectsModel``,
/// ``OpenCountsModel``), which ``TaskLists/run()`` already observes; this model observes
/// the labels and each label's tasks itself, while the screen is shown.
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
    /// Open tasks per label; a label is missing until its first snapshot arrives.
    private var labelCounts: [LabelID: Int] = [:]
    @ObservationIgnored private var labelObservers: [LabelID: Task<Void, Never>] = [:]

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

    /// Observes the labels and their tasks until the calling task is cancelled.
    public func run() async {
        for await labels in repository.labels() {
            let ids = Set(labels.map(\.id))
            for (id, observer) in labelObservers where !ids.contains(id) {
                observer.cancel()
                labelObservers[id] = nil
                labelCounts[id] = nil
            }
            for id in labels.map(\.id) where labelObservers[id] == nil {
                labelObservers[id] = Task { await self.observeLabel(id) }
            }
            self.labels = labels
            hasLoadedLabels = true
        }
        for observer in labelObservers.values {
            observer.cancel()
        }
        labelObservers = [:]
    }

    private func observeLabel(_ id: LabelID) async {
        for await tasks in repository.labelRows(id) {
            guard !Task.isCancelled else { return }
            labelCounts[id] = tasks.count
        }
    }
}

/// One project's screen: its open tasks under section headings ("No section" first,
/// each heading with its count), sorted as the "…" menu says, and its sub-projects at
/// every depth (the Projects list shows two levels only).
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
    @ObservationIgnored private let calendar: Calendar

    public init(
        projectID: ProjectID,
        repository: any Repository,
        undo: UndoCoordinator,
        status: StatusModel,
        projects: ProjectsModel,
        counts: OpenCountsModel,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.projectID = projectID
        self.repository = repository
        self.undo = undo
        self.status = status
        self.projects = projects
        self.counts = counts
        self.calendar = calendar
    }

    /// The project, `nil` while unknown or after it was deleted.
    public var project: Project? { projects.project(projectID) }

    /// `true` when the project list has loaded and this project isn't in it.
    public var isMissing: Bool { projects.hasLoaded && project == nil }

    /// The headings with their tasks, in the current sort order.
    public var sections: [ProjectSectionItem] {
        ProjectSectionLayout.items(groups, sort: sort, calendar: calendar)
    }

    /// Folding belongs to this project in this window. It never changes server order.
    private var folded: Set<SectionID?> = []

    public func isExpanded(_ item: ProjectSectionItem) -> Bool {
        !item.showsHeading || !folded.contains(item.section?.id)
    }

    public func toggle(_ item: ProjectSectionItem) {
        guard item.showsHeading else { return }
        if !folded.insert(item.section?.id).inserted { folded.remove(item.section?.id) }
    }

    /// Keep hidden rows reserved so expanding a parent cannot pull in a folded child.
    public func visibleTasks(in tree: TaskTree) -> [TaskItem] {
        let ids = Set(tasks.map(\.id))
        return sections.filter { isExpanded($0) }.flatMap { item in
            tree.rows(item.tasks, reserving: ids).map(\.task)
        }
    }

    public var tasks: [TaskItem] { sections.flatMap(\.tasks) }

    /// The project's sub-projects at every depth, with their depth below it.
    public var subprojects: [ProjectListItem] {
        ProjectOutline.subprojects(of: projectID, projects: projects.projects, counts: counts.counts)
    }

    public var phase: ListPhase {
        ListPhase(hasLoaded: hasLoaded, isEmpty: groups.isEmpty && subprojects.isEmpty, status: status.status)
    }

    /// Observes the project's grouped tasks until the calling task is cancelled.
    public func run() async {
        for await groups in repository.groupedProjectRows(projectID) {
            self.groups = groups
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

    /// A model for one project's screen with its sections.
    public func projectSectionsModel(_ id: ProjectID, calendar: Calendar = .autoupdatingCurrent) -> ProjectSectionsModel {
        ProjectSectionsModel(
            projectID: id, repository: repository, undo: undo, status: status, projects: projects, counts: counts,
            calendar: calendar)
    }

    /// A model for one label's screen.
    public func labelTasksModel(_ id: LabelID) -> LabelTasksModel {
        LabelTasksModel(labelID: id, repository: repository, undo: undo, status: status, projects: projects)
    }
}
