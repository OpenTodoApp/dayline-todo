import Foundation
import OpenTodoModel
import OpenTodoRepository

/// The screen models of one window, wired to one repository: the shared status,
/// undo and project models, the top-level destinations, and factories for pushed
/// screens. The iPhone and Mac shells each create one per scene.
@MainActor
public final class TaskLists {
    public let repository: any Repository
    /// Whose data ``repository`` holds (issue #54): what stored selections, drags and open
    /// requests of this window are scoped to.
    public let owner: RouteOwner
    public let status: StatusModel
    public let undo: UndoCoordinator
    public let tree = TaskTree()
    /// Today's and Upcoming's outlines in this window, each kept for the state it was worked
    /// out for (``todayOutline``, ``upcomingOutline(showingWaiting:)``).
    let outlines = DayOutlines()
    public let projects: ProjectsModel
    /// The label names the task rows show.
    public let labels: LabelsModel
    /// Managing projects, sections and labels, and the user's rights in shared projects
    /// (issue #320).
    public let structure: StructureModel
    public let today: TodayModel
    public let inbox: InboxModel
    public let upcoming: UpcomingModel
    public let search: SearchModel
    /// The Inbox and Today badges, and each project's open count and progress.
    public let counts: OpenCountsModel
    /// The workspace switcher (issue #196); hidden unless `repository` is a
    /// ``WorkspaceScopedRepository`` of an account with two or more workspaces.
    public let workspaces: WorkspaceSwitcherModel
    /// "Complete the parent too?" after a list completed a parent's last open subtask
    /// (issue #148).
    public let parentOffer: ParentCompletionOffer
    /// "Nothing was moved" after a drop of another account's tasks into this window (issue #54).
    public let refusedDrop = RefusedDropNotice()
    /// The account's shared projects, roles and assignees, and "Show tasks assigned to
    /// others" (issue #159).
    public let team: TeamModel
    /// Assigned to me (issue #159).
    public let assigned: AssignedModel
    /// Which links to other apps open (issue #120).
    public let appLinks: AppLinksModel
    /// The note drafts a task detail could not save and must not lose (issue #27): kept
    /// for the task's next detail in this window, never for another repository.
    public let noteDrafts: NoteDraftShelf
    /// The account's unsaved title, notes, subtask and comment text, which survives the app
    /// ending.
    public let editDrafts: TaskEditDraftStore
    let now: @Sendable () -> Date
    let calendars: CalendarProvider

    /// - Parameters:
    ///   - repository: The data source (a `FixtureRepository` until the live one exists).
    ///   - owner: Whose data `repository` holds; the fixtures for previews and tests.
    ///   - editDrafts: Where the account of `repository` keeps unsaved text; in memory by
    ///     default.
    ///   - toastDuration: How long the undo toast stays.
    ///   - now: The clock for completion times and for the days Upcoming lists.
    ///   - calendar: Pins one calendar and time zone (tests, previews); `nil` follows
    ///     `calendars`.
    ///   - calendars: The user's calendar and time zone, for the days Upcoming lists and the
    ///     part of the day a due time falls in. The lists follow a change while they run.
    public init(
        repository: any Repository,
        owner: RouteOwner = .fixtures,
        editDrafts: TaskEditDraftStore? = nil,
        toastDuration: Duration = TransientUIDuration.undo,
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar? = nil,
        calendars: CalendarProvider = .system
    ) {
        self.repository = repository
        self.owner = owner
        self.now = now
        let calendars = calendar.map { .fixed($0) } ?? calendars
        self.calendars = calendars
        let editDrafts = editDrafts ?? TaskEditDraftStore()
        self.editDrafts = editDrafts
        noteDrafts = NoteDraftShelf(repository: repository, editDrafts: editDrafts)
        status = StatusModel(repository: repository)
        let undo = UndoCoordinator(repository: repository, toastDuration: toastDuration, now: now)
        let parentOffer = ParentCompletionOffer(repository: repository, undo: undo, now: now)
        undo.onCompletedFromList = { [weak parentOffer] task in await parentOffer?.subtaskCompleted(task) }
        self.undo = undo
        self.parentOffer = parentOffer
        projects = ProjectsModel(repository: repository, status: status)
        undo.projects = projects
        let labels = LabelsModel(repository: repository)
        self.labels = labels
        structure = StructureModel(repository: repository, undo: undo) { [weak labels] in labels?.labels ?? [] }
        let team = TeamModel(repository: repository)
        team.projects = projects
        structure.projects = projects
        status.structure = structure
        self.team = team
        assigned = AssignedModel(
            repository: repository, undo: undo, status: status, projects: projects, calendars: calendars)
        today = TodayModel(
            repository: repository, undo: undo, status: status, projects: projects, team: team, calendars: calendars)
        inbox = InboxModel(repository: repository, undo: undo, status: status)
        upcoming = UpcomingModel(
            repository: repository, undo: undo, status: status, projects: projects, team: team, now: now,
            calendars: calendars)
        undo.feedback.today = today
        undo.feedback.inbox = inbox
        undo.feedback.upcoming = upcoming
        counts = OpenCountsModel(repository: repository, today: today)
        workspaces = WorkspaceSwitcherModel(repository: repository)
        appLinks = AppLinksModel(repository: repository)
        search = SearchModel(repository: repository, undo: undo, status: status, projects: projects)
    }

    /// Observes everything the top-level destinations show, until the calling task is
    /// cancelled. Pushed screens observe on their own while they are visible.
    public func run() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.observeSubtasks() }
            group.addTask { await self.editDrafts.removeDrafts(ofTasksMissingIn: self.repository) }
            group.addTask { await self.status.run() }
            group.addTask { await self.undo.followReach() }
            group.addTask { await self.projects.run() }
            group.addTask { await self.labels.run() }
            group.addTask { await self.structure.run() }
            group.addTask { await self.today.run() }
            group.addTask { await self.inbox.run() }
            group.addTask { await self.upcoming.run() }
            group.addTask { await self.counts.run() }
            group.addTask { await self.search.run() }
            group.addTask { await self.workspaces.run() }
            group.addTask { await self.team.run() }
            group.addTask { await self.assigned.run() }
            group.addTask { await self.appLinks.run() }
        }
    }

    /// Observes what a task's own window reads, until the calling task is cancelled (audit
    /// E-7): the detail and its sheets (the sync status, the projects, the labels, the
    /// sections, the team and the apps its links may open), the account's week and day start for its dates
    /// (``UpcomingModel/runSettings()``), and Today and the Inbox for the completion
    /// feedback. The window shows no list, no sidebar, no search and no workspaces, so it
    /// leaves out their observations; the shell's lists (``run()``) remove stale drafts.
    public func runForTaskWindow() async {
        await withDiscardingTaskGroup { group in
            group.addTask { await self.status.run() }
            group.addTask { await self.undo.followReach() }
            group.addTask { await self.projects.run() }
            group.addTask { await self.labels.run() }
            group.addTask { await self.structure.run() }
            group.addTask { await self.today.run() }
            group.addTask { await self.inbox.run() }
            group.addTask { await self.upcoming.runSettings() }
            group.addTask { await self.team.run() }
            group.addTask { await self.appLinks.run() }
        }
    }

    private func observeSubtasks() async {
        for await rows in repository.subtaskRows() {
            tree.update(rows)
        }
    }

    /// The projects a task can be moved to (Move to Project, its sheet and the row
    /// actions), in display order: not the ones the user may only view (issue #334,
    /// ``TeamModel/taskTargets(_:)``).
    public var moveTargets: [ProjectRow] { team.taskTargets(projects.rows) }

    /// ``moveTargets`` for a sheet that the user opened with `shown`. A sheet takes these and never the ones
    /// of now, which can be another owner's since a server restore (issue #81, ``ShownProjects``).
    public func moveTargets(in shown: ShownProjects) -> [ProjectRow] { projects.rows(moveTargets, in: shown) }

    /// A model for one project's list.
    public func projectModel(_ id: ProjectID) -> ProjectModel {
        ProjectModel(projectID: id, repository: repository, undo: undo, status: status, projects: projects, team: team)
    }

    /// The pending appends of one task's note and "Add to note" (issue #321).
    public func noteAppendsModel(_ id: TaskID) -> NoteAppendsModel {
        NoteAppendsModel(taskID: id, repository: repository)
    }

    /// A model for one task's detail. Live list rows can omit detail payloads, so the
    /// live editor waits for the full task before presenting editable content.
    public func detailModel(_ id: TaskID, initialTask: TaskItem? = nil) -> TaskDetailModel {
        let seed = repository.unscoped is LiveRepository ? nil : initialTask
        return TaskDetailModel(
            taskID: id, initialTask: seed, repository: repository, undo: undo, status: status,
            projects: projects, team: team, noteDrafts: noteDrafts, editDrafts: editDrafts, now: now)
    }
}
