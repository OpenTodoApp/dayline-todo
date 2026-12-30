import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoRepository

/// The account's repository as the windows see it: every list, count and label of the
/// workspace chosen on this device, and new Inbox tasks in that workspace (issue #196).
///
/// Upstream OpenTodo v1.15.0: "Every view, group, count, search and quick add SHALL show
/// and act on the current workspace only" (openspec/specs/workspaces/spec.md, "The current
/// workspace on a device"); "A task without a project or parent lands in the current
/// workspace's Inbox" (web/src/lib/ops.ts). An account with one workspace sees everything,
/// so nothing changes there (``WorkspaceScope``).
///
/// What it filters, by ``WorkspaceScope``: Today, Upcoming (dated and planned), the
/// counts, the Inbox, the project and label lists, a label's tasks, search, Assigned to me
/// and the Completed list of every project. What it passes on unchanged: one project's
/// tasks and sections (they follow the project), one task, its subtasks (of a completed one also
/// those in another workspace, which no list there shows) and reminders, the saved
/// locations, the team data, the status, the account settings, refused and purged changes
/// (issue #299) and every write but the one below.
///
/// The one write it changes: creating a task without a project and without a parent adds
/// the current workspace's `workspace_id` (none in the default workspace).
///
/// Reminders, the Watch, Spotlight and the background refresh keep the account's own
/// repository: they act on every workspace.
public final class WorkspaceScopedRepository: Repository {
    /// The account's repository, unfiltered.
    public let base: any Repository
    /// The workspace chosen on this device.
    public let selection: WorkspaceSelection
    private let hub: WorkspaceScopeHub

    public init(base: any Repository, selection: WorkspaceSelection) {
        self.base = base
        self.selection = selection
        hub = WorkspaceScopeHub(base: base, selection: selection)
    }

    deinit {
        let hub = hub
        Task { await hub.stop() }
    }

    /// The scope right away once known, then after every change of the workspaces, the
    /// projects or the choice: what the switcher shows.
    public func scopes() -> AsyncStream<WorkspaceScope> {
        let hub = hub
        let (stream, continuation) = AsyncStream.makeStream(
            of: WorkspaceScope.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await scope in await hub.subscribe() {
                continuation.yield(scope)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// The scope of the choice as it is now. Waits for the workspaces and the projects when
    /// no list has asked for them yet, so it never answers "everything" for "not known yet"
    /// (an App Intent runs without a window, so nothing else subscribes).
    /// - Throws: `CancellationError` when the calling task was cancelled,
    ///   ``WorkspaceScopeError/unavailable`` when the account cannot say (its repository
    ///   closed).
    public func currentScope() async throws -> WorkspaceScope {
        try await hub.current()
    }

    // MARK: Filtered reads

    public func today() -> AsyncStream<TodayBuckets> { scopedToday(base.today()) }
    public func todayAhead(days: Int) -> AsyncStream<TodayAhead> {
        scoped(base.todayAhead(days: days)) { ahead, scope, resolver in
            TodayAhead(
                tasks: scope.tasks(ahead.tasks, parents: await resolver.parents(of: ahead.tasks, in: scope)),
                through: ahead.through)
        }
    }
    public func todayRows() -> AsyncStream<TodayBuckets> { scopedToday(base.todayRows()) }
    public func upcoming() -> AsyncStream<[UpcomingDay]> { scopedUpcoming(base.upcoming()) }
    public func upcomingRows() -> AsyncStream<[UpcomingDay]> { scopedUpcoming(base.upcomingRows()) }

    public func openTaskCounts() -> AsyncStream<OpenTaskCounts> {
        scopedCounts(base.openTaskCounts(), inbox: inbox(), today: today())
    }

    public func sidebarCounts() -> AsyncStream<OpenTaskCounts> {
        scopedCounts(base.sidebarCounts(), inbox: inboxRows(), today: todayRows())
    }

    public func completedTaskCounts() -> AsyncStream<[ProjectID: Int]> {
        scoped(base.completedTaskCounts()) { counts, scope, _ in scope.completedCounts(counts) }
    }

    public func inboxRows() -> AsyncStream<[TaskItem]> { scopedTasks(base.inboxRows()) }
    public func plannedRows() -> AsyncStream<[TaskItem]> { scopedTasks(base.plannedRows()) }
    public func assignedRows() -> AsyncStream<[TaskItem]> { scopedTasks(base.assignedRows()) }
    public func labelRows(_ id: LabelID) -> AsyncStream<[TaskItem]> { scopedTasks(base.labelRows(id)) }
    /// The account's own counts while nothing is filtered. With two or more workspaces every label's
    /// filtered list is counted: a task without a known project belongs where its parent task does, which
    /// only ``WorkspaceScope`` tells, with parents a label's list does not hold (docs/architecture.md,
    /// "Workspaces").
    public func labelCounts() -> AsyncStream<[LabelID: Int]> {
        let (base, hub) = (base, hub)
        let (stream, continuation) = AsyncStream.makeStream(
            of: [LabelID: Int].self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var partitioned: Bool?
            var inner: Task<Void, Never>?
            for await scope in await hub.subscribe() where partitioned != scope.isPartitioned {
                partitioned = scope.isPartitioned
                // Ended before the next one starts, so it never sends a count after it.
                inner?.cancel()
                await inner?.value
                let source =
                    scope.isPartitioned
                    ? LabelRowCounts.stream(of: Self.scopedLabels(base, hub)) {
                        Self.scopedTasks(base.labelRows($0), base, hub)
                    }
                    : base.labelCounts()
                inner = Task {
                    for await counts in source { continuation.yield(counts) }
                }
            }
            inner?.cancel()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
    public func searchRows(_ text: String) -> AsyncStream<[TaskItem]> { scopedTasks(base.searchRows(text)) }
    public func projectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.projectRows(id) }
    public func groupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProjectRows(id) }

    public func inbox() -> AsyncStream<[TaskItem]> {
        scopedTasks(base.inbox())
    }

    public func planned() -> AsyncStream<[TaskItem]> {
        scopedTasks(base.planned())
    }

    public func projects() -> AsyncStream<[Project]> {
        scoped(base.projects()) { projects, scope, _ in scope.projects(projects) }
    }

    public func listedProjects() -> AsyncStream<ListedProjects> {
        scoped(base.listedProjects()) { listed, scope, _ in
            ListedProjects(projects: scope.projects(listed.projects), mark: listed.mark)
        }
    }

    public func trash() -> AsyncStream<[TrashItem]> { base.trash() }
    public func restore(_ item: TrashItem.ID) async throws { try await base.restore(item) }

    public func labels() -> AsyncStream<[TaskLabel]> { Self.scopedLabels(base, hub) }

    public func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        scopedTasks(base.labelTasks(id))
    }

    public func search(_ text: String) -> AsyncStream<[TaskItem]> {
        scopedTasks(base.search(text))
    }

    /// Assigned to me shows the current workspace's tasks, like every list (issue #159).
    public func assignedToMe() -> AsyncStream<[TaskItem]> {
        scopedTasks(base.assignedToMe())
    }

    /// Every project's Completed list is the current workspace's. A long history is
    /// paged by the store; filtered, the page is cut after the filter, so with more than
    /// one workspace the store is asked for the whole history (documented trade-off,
    /// docs/architecture.md, "Workspaces"). A project's own list is passed on unchanged.
    public func completed(_ completedScope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        guard completedScope == .all else { return base.completed(completedScope, limit: limit) }
        let base = base
        let hub = hub
        let (stream, continuation) = AsyncStream.makeStream(of: CompletedPage.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            var partitioned: Bool?
            var inner: Task<Void, Never>?
            for await scope in await hub.subscribe() {
                if partitioned != scope.isPartitioned {
                    // Unfiltered: the store's own page. Filtered: every completed task, then cut.
                    partitioned = scope.isPartitioned
                    inner?.cancel()
                    let source = base.completed(.all, limit: scope.isPartitioned ? Int.max : limit)
                    inner = Task {
                        for await (page, scope) in StreamCombiner.combine(source, await hub.subscribe()) {
                            guard scope.isPartitioned else {
                                continuation.yield(page)
                                continue
                            }
                            let kept = scope.tasks(page.tasks)
                            continuation.yield(CompletedPage(tasks: Array(kept.prefix(limit)), totalCount: kept.count))
                        }
                    }
                }
            }
            inner?.cancel()
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    // MARK: Passed on unchanged

    public func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> { base.project(id) }
    public func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> { base.sections(projectID) }
    public func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { base.groupedProject(id) }
    public func places() -> AsyncStream<[Place]> { base.places() }
    public var reminderRevision: UInt64 { base.reminderRevision }

    public func reminderChanges() -> AsyncStream<Void> { base.reminderChanges() }

    public func sectionChanges() -> AsyncStream<Void> { base.sectionChanges() }

    public func reminderSnapshot() async throws -> ReminderSnapshot { try await base.reminderSnapshot() }

    public func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> { base.reminders(of: taskID) }
    /// A task's comments are not filtered: the task detail shows them for a task it opened
    /// (issue #159).
    public func comments(of taskID: TaskID) -> AsyncStream<[TaskComment]> { base.comments(of: taskID) }
    public func subtaskRows() -> AsyncStream<[TaskItem]> { scopedTasks(base.subtaskRows()) }
    public func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> { base.subtasks(of: taskID) }
    public func subtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        base.subtaskChecklist(of: taskID)
    }
    public func task(_ id: TaskID) -> AsyncStream<TaskItem?> { base.task(id) }
    public func taskOrigin(_ id: TaskID) -> AsyncStream<TaskOrigin> { base.taskOrigin(id) }
    public func currentTask(_ id: TaskID) async throws -> TaskItem? { try await base.currentTask(id) }
    public func currentSubtasks(of taskID: TaskID) async throws -> [TaskItem] {
        try await base.currentSubtasks(of: taskID)
    }
    public func currentSections(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try await base.currentSections(projectID)
    }
    /// The current workspace's, like ``projects()``.
    public func currentProjects() async throws -> [Project] {
        let projects = try await base.currentProjects()
        return try await currentScope().projects(projects)
    }
    /// The whole account's local copy, in every workspace.
    public func localDataHealth() -> AsyncStream<LocalDataHealth> { base.localDataHealth() }
    public func retryLocalReads() { base.retryLocalReads() }
    public func keepsOpenSubtasks() -> AsyncStream<Bool> { base.keepsOpenSubtasks() }
    public func groupsTodayByDayPart() -> AsyncStream<Bool> { base.groupsTodayByDayPart() }
    public func offersTimeSectors() -> AsyncStream<Bool> { base.offersTimeSectors() }
    /// The day order is the account's (issue #390), the same in every workspace.
    public func dayOrder() -> AsyncStream<DayOrderSettings> { base.dayOrder() }
    public func workspaces() -> AsyncStream<[Workspace]> { base.workspaces() }
    /// Roles and members are the account's, in every workspace (issue #159).
    public func team() -> AsyncStream<Team> { base.team() }
    /// Profile pictures are the account's, in every workspace (issue #397).
    public func avatar(of user: UserID, version: Int?) async -> Data? {
        await base.avatar(of: user, version: version)
    }
    public func ownAvatarVersion() -> AsyncStream<Int?> { base.ownAvatarVersion() }
    public func refreshedOwnAvatarVersion() async -> Int? { await base.refreshedOwnAvatarVersion() }
    public func replacement(of id: TaskID) async -> TaskID? { await base.replacement(of: id) }
    public func withheldKeys(of id: TaskID) async throws -> Set<String> { try await base.withheldKeys(of: id) }
    public func openedTask(_ id: TaskID) async throws -> OpenedTask { try await base.openedTask(id) }
    /// Placed like ``perform(_:)``.
    public func perform(_ command: Command, on opened: OpenedTask) async throws -> CommandID? {
        try await base.perform(try await placed(command), on: opened)
    }
    public func actOnOccurrence(_ action: OccurrenceAction, on opened: OpenedTask) async throws -> CommandID? {
        try await base.actOnOccurrence(action, on: opened)
    }
    public func discardRejectedChanges(on opened: OpenedTask) async throws -> Bool {
        try await base.discardRejectedChanges(on: opened)
    }
    public func appendToNote(on opened: OpenedTask, text: String, appendID: String) async throws {
        try await base.appendToNote(on: opened, text: text, appendID: appendID)
    }
    /// The undo history is the account's, in every workspace.
    public func undoReachChanges() -> AsyncStream<Void> { base.undoReachChanges() }
    public func undosOutOfReach(among steps: Set<CommandID>) async throws -> Set<CommandID> {
        try await base.undosOutOfReach(among: steps)
    }
    public func isKeptAway(
        tasks: Set<TaskID>, projects: Set<ProjectID>, since mark: RestoreMark
    ) async throws -> Bool {
        try await base.isKeptAway(tasks: tasks, projects: projects, since: mark)
    }
    /// Placed like ``perform(_:)``.
    public func performUnlessKeptAway(
        _ command: Command, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        try await base.performUnlessKeptAway(try await placed(command), since: mark, on: opened)
    }
    public func actOnOccurrenceUnlessKeptAway(
        _ action: OccurrenceAction, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        try await base.actOnOccurrenceUnlessKeptAway(action, since: mark, on: opened)
    }
    public func restoreMark() async throws -> RestoreMark { try await base.restoreMark() }
    /// Placed like ``perform(_:)``, which only places a task without a project.
    public func create(
        _ task: TaskItem, id: CommandID, chosenAt mark: RestoreMark, isKnown: Bool
    ) async throws -> CommandID {
        guard task.projectID != nil else { return try await perform(.create(id: id, task: task)) }
        return try await base.create(task, id: id, chosenAt: mark, isKnown: isKnown)
    }
    /// Placed like ``perform(_:)``.
    public func perform(_ command: Command, chosenAt mark: RestoreMark) async throws -> CommandID? {
        try await base.perform(try await placed(command), chosenAt: mark)
    }
    public func namesakes() -> AsyncStream<[TaskID: TaskNamesake]> { base.namesakes() }
    public func isAnother(_ shown: ShownTask) async throws -> Bool { try await base.isAnother(shown) }
    /// Placed like ``perform(_:)``.
    public func perform(
        _ command: Command, for shown: ShownTask, ifUnchangedSince revision: CompletionRevision?
    ) async throws -> Bool {
        try await base.perform(try await placed(command), for: shown, ifUnchangedSince: revision)
    }
    /// "Show tasks assigned to others" is the account's synced choice (issue #159), the
    /// same in every workspace.
    public func showsOthersTasks() -> AsyncStream<Bool> { base.showsOthersTasks() }
    /// The apps whose links may open are the account's too (issue #120).
    public func appLinks() -> AsyncStream<AppLinkSettings> { base.appLinks() }
    public func currentAppLinks() async throws -> AppLinkSettings { try await base.currentAppLinks() }
    public func showsMaps() -> AsyncStream<Bool> { base.showsMaps() }
    /// Address search is not filtered: the server answers for the whole account (issue #93).
    public func searchPlaces(_ query: String, language: String) async throws(PlaceSearchError)
        -> [PlaceSearchResult]
    {
        try await base.searchPlaces(query, language: language)
    }
    public var supportsServerQuickAddParsing: Bool { base.supportsServerQuickAddParsing }

    /// Quick Add's parse is not filtered: the server reads the line with every project of
    /// the account (issue #313).
    public func parseQuickAdd(_ line: String, today: CalendarDay, now: WallTime) async throws
        -> QuickAddParseAnswer?
    {
        try await base.parseQuickAdd(line, today: today, now: now)
    }
    public func status() -> AsyncStream<RepositoryStatus> { base.status() }
    /// The Watch's list: every workspace, as the account's repository.
    public func completedToday() -> AsyncStream<[TaskItem]> { base.completedToday() }
    public func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> { base.commandSyncState(id) }
    public func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState {
        try await base.commandSyncStateSnapshot(id)
    }
    public func weekStart() -> AsyncStream<WeekStart> { base.weekStart() }
    public var dayStartMinutes: Int { base.dayStartMinutes }
    public func dayChanges() -> AsyncStream<Void> { base.dayChanges() }

    // MARK: Writes

    /// Performs `command` on the account's repository. A new task without a project and
    /// without a parent goes into the current workspace's Inbox; a task that leaves its
    /// project for the Inbox stays in the workspace it was in.
    @discardableResult
    public func perform(_ command: Command) async throws -> CommandID {
        try await base.perform(try await placed(command))
    }

    /// Creates `task` in `workspace`, the one it was written for, or nowhere (issue #59).
    ///
    /// ``perform(_:)`` puts a new Inbox task into whatever workspace this device shows by
    /// then. Here the workspace is checked against the account and the choice as they are
    /// now, and an Inbox task is placed from that same check, so a switch while the task is
    /// written never sends it elsewhere.
    /// - Parameters:
    ///   - workspace: `nil` for a task written while the account had no workspaces.
    ///   - mark: When its project was chosen (``Repository/create(_:id:chosenAt:isKnown:)``).
    ///     Without one, a project a restore keeps aside is refused.
    ///   - isKnown: Whether this device has had that project, so that it is gone when it is missing.
    /// - Throws: ``WorkspaceScopeError/notShown`` or ``WorkspaceScopeError/gone`` when the
    ///   task does not belong into the workspace shown now, ``WorkspaceScopeError/unavailable``
    ///   when the account cannot say; nothing is written then.
    @discardableResult
    public func create(
        _ task: TaskItem, id: CommandID, in workspace: Workspace?, chosenAt mark: RestoreMark = RestoreMark(),
        isKnown: Bool = false
    ) async throws -> CommandID {
        let scope = try await placementScope()
        if let problem = scope.problem(placing: workspace) { throw problem }
        var placed = task
        if task.projectID == nil, task.parentID == nil { placed.workspaceID = scope.workspaceIDForNewItems }
        return try await base.create(placed, id: id, chosenAt: mark, isKnown: isKnown)
    }

    /// The workspaces and the choice as they are now, read from the account and not from what
    /// the lists follow. Without the projects, so that projects that cannot be read never hold
    /// up a capture.
    func placementScope() async throws -> WorkspaceScope {
        try await hub.placement()
    }

    /// `command` with the workspace it needs: the current one written into a new Inbox
    /// task (upstream web/src/lib/ops.ts v1.15.0: "A task without a project or parent lands
    /// in the current workspace's Inbox"), and, for a task leaving its project for no
    /// project and no parent, the workspace it is in now ("Leaving its project for the
    /// Inbox, a task keeps the workspace it was in", #508), written only when its own
    /// value differs. With fewer than two workspaces nothing is added.
    ///
    /// Waits for the workspaces when they are not known yet, and throws instead of writing
    /// the task into the default workspace when they cannot be read (``currentScope()``).
    func placed(_ command: Command) async throws -> Command {
        switch command {
        case let .create(id, task):
            guard task.projectID == nil, task.parentID == nil, task.workspaceID == nil,
                let workspace = try await hub.workspaceIDForNewItems()
            else { return command }
            var placed = task
            placed.workspaceID = workspace
            return .create(id: id, task: placed)
        case let .move(id, taskID, from, to):
            guard to.workspace == nil, to.projectID == nil, to.parentID == nil, from.projectID != nil else {
                return command
            }
            let scope = try await currentScope()
            guard scope.isPartitioned, let task = try await base.currentTask(taskID) else {
                return command
            }
            let parents = await ParentResolver(base: base).parents(of: [task], in: scope)
            let current = scope.partition.workspace(ofTask: task) { parents[$0] }
            let keep = current == scope.partition.defaultID ? nil : current
            guard keep != task.workspaceID else { return command }
            var from = from
            var to = to
            from.workspace = WorkspaceAssignment(task.workspaceID)
            to.workspace = WorkspaceAssignment(keep)
            return .move(id: id, taskID: taskID, from: from, to: to)
        default:
            return command
        }
    }

    @discardableResult
    public func undo(_ commandID: CommandID) async throws -> CommandID {
        try await base.undo(commandID)
    }

    @discardableResult
    public func actOnOccurrence(_ action: OccurrenceAction) async throws -> CommandID {
        try await base.actOnOccurrence(action)
    }

    public func retryFailed() async {
        await base.retryFailed()
    }

    /// Performs a structure change (issue #320) on the account's repository. A new
    /// top-level project and a new label start in the current workspace ("A top-level
    /// project starts in the current workspace; a sub-project follows its parent",
    /// upstream web/src/lib/ops.ts v1.15.0, `createProject`; `createLabel` in labels.ts
    /// writes the same `workspaceFields()`).
    @discardableResult
    public func perform(_ command: StructureCommand) async throws -> CommandID {
        try await base.perform(try await placed(command))
    }

    /// Placed like ``perform(_:)-(StructureCommand)``.
    public func perform(
        _ command: StructureCommand, enteredFor project: ProjectID, at mark: RestoreMark
    ) async throws -> CommandID? {
        try await base.perform(try await placed(command), enteredFor: project, at: mark)
    }

    /// `command` with the current workspace written into a new top-level project or a new
    /// label that names none; nothing in the default workspace.
    func placed(_ command: StructureCommand) async throws -> StructureCommand {
        switch command.intent {
        case let .createProject(id, name, color, nil, nil):
            guard let workspace = try await hub.workspaceIDForNewItems() else { return command }
            return StructureCommand(
                .createProject(id, name: name, color: color, parentID: nil, workspaceID: workspace), id: command.id)
        case let .createLabel(id, name, color, nil):
            guard let workspace = try await hub.workspaceIDForNewItems() else { return command }
            return StructureCommand(.createLabel(id, name: name, color: color, workspaceID: workspace), id: command.id)
        default:
            return command
        }
    }

    public func noteAppends(of taskID: TaskID) -> AsyncStream<[NoteAppend]> { base.noteAppends(of: taskID) }

    public func appendToNote(_ taskID: TaskID, text: String, appendID: String) async throws {
        try await base.appendToNote(taskID, text: text, appendID: appendID)
    }

    // MARK: Refused and purged changes (issue #299), passed on unchanged

    public func rejectedChange(of taskID: TaskID) async throws -> RejectedChange? {
        try await base.rejectedChange(of: taskID)
    }

    public func discardRejectedChanges(of taskID: TaskID) async throws {
        try await base.discardRejectedChanges(of: taskID)
    }

    /// Every workspace's: a purged task is gone from all of them.
    public func purgedUnsentChanges() -> AsyncStream<Int> { base.purgedUnsentChanges() }

    public func dismissPurgedUnsentChanges() async {
        await base.dismissPurgedUnsentChanges()
    }

    /// Every workspace's: the account lost the projects, whichever workspace is chosen (issue #81).
    public func restoreAccessNotice() -> AsyncStream<RestoreAccessNotice?> { base.restoreAccessNotice() }

    public func dismissRestoreAccessNotice(_ id: RestoreAccessNotice.ID) async {
        await base.dismissRestoreAccessNotice(id)
    }

    /// Every workspace's: the two projects can be in different ones (issue #81).
    public func stoppedMoveNotice() -> AsyncStream<StoppedMoveNotice?> { base.stoppedMoveNotice() }

    public func dismissStoppedMoveNotice(_ id: StoppedMoveNotice.ID) async {
        await base.dismissStoppedMoveNotice(id)
    }

    /// Every workspace's: the notice belongs to the account (issue #26).
    public func refusedStructureChanges() -> AsyncStream<[RefusedStructureChange]> {
        base.refusedStructureChanges()
    }

    public func dismissRefusedStructureChange(_ id: CommandID) async {
        await base.dismissRefusedStructureChange(id)
    }

    /// The account's "Complete subtasks with parent" choice (issue #148): an account
    /// setting, the same in every workspace.
    public func setKeepsOpenSubtasks(_ keeps: Bool) async throws {
        try await base.setKeepsOpenSubtasks(keeps)
    }

    /// The account's "Show tasks assigned to others" choice (issue #159): an account
    /// setting, the same in every workspace.
    public func setShowsOthersTasks(_ shows: Bool) async throws {
        try await base.setShowsOthersTasks(shows)
    }

    /// The account's list of apps, the same in every workspace (issue #120).
    public func changeAppLinks(_ change: AppLinkChange) async throws { try await base.changeAppLinks(change) }

    // MARK: Plumbing

    /// `source` through `transform` with the latest scope, again whenever either changes.
    private func scoped<Element: Sendable, Output: Sendable>(
        _ source: AsyncStream<Element>,
        _ transform: @escaping @Sendable (Element, WorkspaceScope, ParentResolver) async -> Output
    ) -> AsyncStream<Output> {
        Self.scoped(source, base, hub, transform)
    }

    /// Without this repository, for a stream that opens others later: an open list never keeps it alive.
    private static func scoped<Element: Sendable, Output: Sendable>(
        _ source: AsyncStream<Element>, _ base: any Repository, _ hub: WorkspaceScopeHub,
        _ transform: @escaping @Sendable (Element, WorkspaceScope, ParentResolver) async -> Output
    ) -> AsyncStream<Output> {
        let resolver = ParentResolver(base: base)
        let (stream, continuation) = AsyncStream.makeStream(of: Output.self, bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await (element, scope) in StreamCombiner.combine(source, await hub.subscribe()) {
                continuation.yield(await transform(element, scope, resolver))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    private func scopedToday(_ source: AsyncStream<TodayBuckets>) -> AsyncStream<TodayBuckets> {
        scoped(source) { buckets, scope, resolver in
            scope.today(buckets, parents: await resolver.parents(of: buckets.all, in: scope))
        }
    }

    private func scopedUpcoming(_ source: AsyncStream<[UpcomingDay]>) -> AsyncStream<[UpcomingDay]> {
        scoped(source) { days, scope, resolver in
            scope.upcoming(days, parents: await resolver.parents(of: days.flatMap(\.tasks), in: scope))
        }
    }

    private func scopedCounts(
        _ source: AsyncStream<OpenTaskCounts>, inbox: AsyncStream<[TaskItem]>, today: AsyncStream<TodayBuckets>
    ) -> AsyncStream<OpenTaskCounts> {
        let parts = StreamCombiner.combine(source, StreamCombiner.combine(inbox, today))
        return scoped(parts) { parts, scope, _ in
            let (counts, (inbox, today)) = parts
            return scope.counts(counts, inbox: inbox, today: today)
        }
    }

    /// A task list through ``WorkspaceScope/tasks(_:parents:)``.
    private func scopedTasks(_ source: AsyncStream<[TaskItem]>) -> AsyncStream<[TaskItem]> {
        Self.scopedTasks(source, base, hub)
    }

    private static func scopedTasks(
        _ source: AsyncStream<[TaskItem]>, _ base: any Repository, _ hub: WorkspaceScopeHub
    ) -> AsyncStream<[TaskItem]> {
        scoped(source, base, hub) { tasks, scope, resolver in
            scope.tasks(tasks, parents: await resolver.parents(of: tasks, in: scope))
        }
    }

    private static func scopedLabels(_ base: any Repository, _ hub: WorkspaceScopeHub) -> AsyncStream<[TaskLabel]> {
        scoped(base.labels(), base, hub) { labels, scope, _ in scope.labels(labels) }
    }
}

extension Repository {
    /// The account's own repository: the one under a ``WorkspaceScopedRepository``, else
    /// this one. For what needs the live or fixture repository itself (Sync Now, the
    /// unsent-changes count).
    public var unscoped: any Repository {
        (self as? WorkspaceScopedRepository)?.base ?? self
    }
}

/// Why a ``WorkspaceScopedRepository`` did not write a new item.
public enum WorkspaceScopeError: Error, Hashable, Sendable {
    /// The account's workspaces could not be read, so nothing says where the item belongs.
    case unavailable
    /// This device shows another workspace than the one the item was written for.
    case notShown
    /// The account is not in the workspace the item was written for any more.
    case gone
}

extension WorkspaceScope {
    /// The workspace new items go to: the current one, or an account's only one; `nil` while
    /// the account has none (a server without workspaces, or before the first sync).
    var home: Workspace? { currentWorkspace ?? workspaces.first }

    /// Why an item written for `workspace` can't be placed here; `nil` when it can. Without
    /// any workspaces everything is in the default one.
    func problem(placing workspace: Workspace?) -> WorkspaceScopeError? {
        guard let home else { return workspace?.isDefault == false ? .gone : nil }
        guard let workspace else { return .notShown }
        if workspace.id == home.id { return nil }
        return workspaces.contains { $0.id == workspace.id } ? .notShown : .gone
    }
}

/// The latest ``WorkspaceScope`` of one account, shared by every filtered stream of a
/// ``WorkspaceScopedRepository``: one observation of the workspaces, the projects and the
/// choice, however many lists are open.
actor WorkspaceScopeHub {
    private let base: any Repository
    private let selection: WorkspaceSelection
    private(set) var latest: WorkspaceScope?
    private var subscribers: [UUID: AsyncStream<WorkspaceScope>.Continuation] = [:]
    private var observation: Task<Void, Never>?
    private var stopped = false

    init(base: any Repository, selection: WorkspaceSelection) {
        self.base = base
        self.selection = selection
    }

    /// The latest scope right away once known, then every new one.
    func subscribe() -> AsyncStream<WorkspaceScope> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: WorkspaceScope.self, bufferingPolicy: .bufferingNewest(1))
        // A list can enqueue its subscription just before its repository goes away.
        guard !stopped else {
            continuation.finish()
            return stream
        }
        let token = UUID()
        subscribers[token] = continuation
        if let latest {
            // The observation follows a new choice a moment later; a list read meanwhile must
            // not show the previous workspace.
            let follows = latest.current == chosenWorkspace(in: latest.workspaces)
            continuation.yield(
                follows
                    ? latest
                    : WorkspaceScope(
                        workspaces: latest.workspaces, projects: latest.allProjects, chosen: selection.chosen))
        }
        continuation.onTermination = { _ in Task { await self.unsubscribe(token) } }
        startIfNeeded()
        return stream
    }

    /// The scope of the choice as it is now, read from the account when nothing subscribed
    /// yet. It starts no observation: an App Intent reads once and is done.
    func current() async throws -> WorkspaceScope {
        if let known = latest, known.current == chosenWorkspace(in: known.workspaces) { return known }
        // Not known yet, or the choice changed and the observation has not followed.
        async let workspaces = currentValue(of: base.workspaces())
        async let projects = currentValue(of: base.projects())
        guard let workspaces = await workspaces, let projects = await projects else { throw Self.unavailable() }
        return WorkspaceScope(workspaces: workspaces, projects: projects, chosen: selection.chosen)
    }

    /// ``WorkspaceScope/workspaceIDForNewItems`` of the choice as it is now. Needs the
    /// workspaces only, so projects that cannot be read never hold up a capture.
    func workspaceIDForNewItems() async throws -> WorkspaceID? {
        var known = latest?.workspaces
        if known == nil { known = await currentValue(of: base.workspaces()) }
        guard let known else { throw Self.unavailable() }
        return WorkspaceScope(workspaces: known, projects: [], chosen: selection.chosen).workspaceIDForNewItems
    }

    /// See ``WorkspaceScopedRepository/placementScope()``. ``latest`` follows a change of the
    /// workspaces a moment later, so it only stands in when the account no longer answers.
    func placement() async throws -> WorkspaceScope {
        var workspaces = await currentValue(of: base.workspaces())
        try Task.checkCancellation()
        if workspaces == nil { workspaces = latest?.workspaces }
        guard let workspaces else { throw Self.unavailable() }
        return WorkspaceScope(workspaces: workspaces, projects: [], chosen: selection.chosen)
    }

    /// Why a read ended without a value.
    private static func unavailable() -> any Error {
        Task.isCancelled ? CancellationError() : WorkspaceScopeError.unavailable
    }

    /// What ``WorkspaceScope/current`` is for the stored choice among `workspaces`.
    private func chosenWorkspace(in workspaces: [Workspace]) -> WorkspaceID? {
        workspaces.count > 1 ? WorkspaceScope.resolve(selection.chosen, in: workspaces) : nil
    }

    /// Ends the observation and every subscription.
    func stop() {
        stopped = true
        latest = nil
        observation?.cancel()
        observation = nil
        for subscriber in subscribers.values { subscriber.finish() }
        subscribers = [:]
    }

    private func unsubscribe(_ token: UUID) {
        subscribers[token] = nil
    }

    private func startIfNeeded() {
        guard observation == nil else { return }
        let sources = StreamCombiner.combine(
            StreamCombiner.combine(base.workspaces(), base.projects()), selection.changes())
        observation = Task { [weak self] in
            for await ((workspaces, projects), chosen) in sources {
                await self?.publish(WorkspaceScope(workspaces: workspaces, projects: projects, chosen: chosen))
            }
        }
    }

    private func publish(_ scope: WorkspaceScope) {
        guard !stopped else { return }
        latest = scope
        for subscriber in subscribers.values { subscriber.yield(scope) }
    }
}

/// Finds the parent tasks the partition needs and a list does not hold: a task without
/// a known project follows its parent task (upstream `Partition.taskRow`). They are read
/// again for every list update.
///
/// The live repository on SQLite reads several parents and all their ancestors together
/// (`LiveRepository.ancestorObservation`), one query per level however many there are
/// (issue #61). Each is read through ``Repository/currentTask(_:)`` where the repository
/// cannot do that, and when there is only one, which costs one query per level anyway.
final class ParentResolver: Sendable {
    private let base: any Repository
    /// Reads tasks with their ancestors; `nil` when the repository cannot.
    private let together: (@Sendable (Set<TaskID>) -> AsyncStream<[TaskID: TaskItem?]>)?

    init(base: any Repository) {
        self.base = base
        together = (base.unscoped as? LiveRepository)?.ancestorSnapshot
    }

    /// The parents `tasks` refer to and do not hold, at any depth (up to
    /// ``WorkspacePartition``'s limit); empty while nothing is filtered.
    func parents(of tasks: [TaskItem], in scope: WorkspaceScope) async -> [TaskID: TaskItem] {
        var missing = scope.missingParents(of: tasks)
        guard !missing.isEmpty else { return [:] }
        let listed = Set(tasks.map(\.id))
        let read = await readTogether(missing)
        var found: [TaskID: TaskItem] = [:]
        var rounds = 0
        while !missing.isEmpty, rounds < 64, !Task.isCancelled {
            rounds += 1
            var next: [TaskItem] = []
            for id in missing {
                let parent: TaskItem?
                if let read {
                    // More than the walk needs was read: only what it reaches counts.
                    parent = read[id] ?? nil
                } else {
                    parent = try? await base.currentTask(id)
                }
                if let parent {
                    found[id] = parent
                    next.append(parent)
                }
            }
            missing = scope.missingParents(of: next, known: found).subtracting(listed)
        }
        return found
    }

    /// The tasks with `ids` and their ancestors as of one moment: `nil` for a task that is
    /// gone or hidden, no entry for a damaged one. `nil` when each is to be read on its own,
    /// or once the calling task is cancelled.
    private func readTogether(_ ids: Set<TaskID>) async -> [TaskID: TaskItem?]? {
        guard let together, ids.count > 1 else { return nil }
        // A failed snapshot falls back to individual reads.
        for await read in together(ids) { return read }
        return nil
    }
}

/// One value of either stream of ``StreamCombiner/combine(_:_:)``.
private enum CombinedEvent<A: Sendable, B: Sendable>: Sendable {
    case a(A)
    case b(B)
}

/// Combines async streams: the latest value of each, once every one has yielded.
enum StreamCombiner {
    /// Yields `(a, b)` with the latest of each after either yields, once both have. Ends
    /// when both have ended; cancel the iterating task to stop.
    static func combine<A: Sendable, B: Sendable>(
        _ a: AsyncStream<A>, _ b: AsyncStream<B>
    ) -> AsyncStream<(A, B)> {
        let (events, eventContinuation) = AsyncStream.makeStream(of: CombinedEvent<A, B>.self)
        let (stream, continuation) = AsyncStream.makeStream(of: (A, B).self, bufferingPolicy: .bufferingNewest(1))
        let forwarding = Task {
            await withDiscardingTaskGroup { group in
                group.addTask { for await value in a { eventContinuation.yield(.a(value)) } }
                group.addTask { for await value in b { eventContinuation.yield(.b(value)) } }
            }
            eventContinuation.finish()
        }
        let task = Task {
            var latestA: A?
            var latestB: B?
            for await event in events {
                switch event {
                case let .a(value): latestA = value
                case let .b(value): latestB = value
                }
                if let latestA, let latestB { continuation.yield((latestA, latestB)) }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in
            forwarding.cancel()
            task.cancel()
        }
        return stream
    }
}
