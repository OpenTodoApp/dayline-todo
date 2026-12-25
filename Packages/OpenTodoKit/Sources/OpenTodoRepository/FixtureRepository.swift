import Foundation
import OpenTodoAPI
import OpenTodoModel
import OpenTodoPersistence
import OpenTodoSync

/// An in-memory ``Repository`` for the prototype, Xcode Previews and tests.
///
/// It behaves like the live repository from the UI's point of view (local-first
/// writes, a pending-changes queue, undo) and can simulate the situations the UI must
/// handle:
/// - **Latency:** every write waits `latency` before it applies.
/// - **Offline:** ``setOffline(_:)``. Writes still succeed locally and stay pending
///   (``SyncState/notSynced``) until the repository goes online again, which
///   "syncs" them.
/// - **Failures:** ``setFailure(_:)``. `perform` throws an ``AppError`` and changes
///   nothing; or the write applies locally and its sync fails
///   (``SyncState/failed(_:)``); or the server refuses the write for good and its
///   value wins (``SyncState/rejected(reason:)``).
///
/// Deletes are kept as tombstones, as on the server, and hidden from every query. An
/// open subtask of a completed parent is only in that parent's subtasks, as in the live
/// repository (issue #136); ``setKeepsOpenSubtasks(_:)`` sets the account setting.
/// It has no server. Today, Upcoming and the counts are recomputed on every change, not
/// at midnight; ``simulateDayChange()`` stands in for the day start.
public actor FixtureRepository: Repository {
    /// A simulated failure.
    public enum Failure: Hashable, Sendable {
        /// `perform` and `undo` throw the error and change nothing, until cleared.
        case throwing(AppError)
        /// The next `perform` or `undo` throws the error, then the failure clears.
        case throwingOnce(AppError)
        /// The next `perform` or `undo` fails as if the device's database could not be
        /// written (``StorageFailure``), then the failure clears.
        case storageFailingOnce
        /// Writes apply locally, but their sync fails with the error: the task is
        /// marked ``SyncState/failed(_:)`` and the change stays queued.
        case failingSync(AppError)
        /// The server refuses every write for good with `reason` (for example
        /// `forbidden`) and returns its own value: the local change is reverted and
        /// the task is marked ``SyncState/rejected(reason:)``.
        case rejecting(reason: String)
    }

    private struct LogEntry {
        var command: Command
        var isUndone = false
    }

    private enum Observer: Sendable {
        case today(AsyncStream<TodayBuckets>.Continuation)
        case todayAhead(Int, AsyncStream<TodayAhead>.Continuation)
        case upcoming(AsyncStream<[UpcomingDay]>.Continuation)
        case counts(AsyncStream<OpenTaskCounts>.Continuation)
        case completedCounts(AsyncStream<[ProjectID: Int]>.Continuation)
        case inbox(AsyncStream<[TaskItem]>.Continuation)
        case planned(AsyncStream<[TaskItem]>.Continuation)
        case projects(AsyncStream<[Project]>.Continuation)
        case trash(AsyncStream<[TrashItem]>.Continuation)
        case project(ProjectID, AsyncStream<[TaskItem]>.Continuation)
        case sections(ProjectID, AsyncStream<[ProjectSection]>.Continuation)
        case groupedProject(ProjectID, AsyncStream<[SectionGroup]>.Continuation)
        case labels(AsyncStream<[TaskLabel]>.Continuation)
        case labelTasks(LabelID, AsyncStream<[TaskItem]>.Continuation)
        case places(AsyncStream<[Place]>.Continuation)
        case reminders(TaskID, AsyncStream<[Reminder]>.Continuation)
        case comments(TaskID, AsyncStream<[TaskComment]>.Continuation)
        case subtaskRows(AsyncStream<[TaskItem]>.Continuation)
        case subtasks(TaskID, AsyncStream<[TaskItem]>.Continuation)
        case subtaskChecklist(TaskID, AsyncStream<[SubtaskChecklist.Row]>.Continuation)
        case search(String, AsyncStream<[TaskItem]>.Continuation)
        case status(AsyncStream<RepositoryStatus>.Continuation)
        case completedToday(AsyncStream<[TaskItem]>.Continuation)
        case completed(CompletedScope, Int, AsyncStream<CompletedPage>.Continuation)
        case command(CommandID, AsyncStream<CommandSyncState>.Continuation)
        case weekStart(AsyncStream<WeekStart>.Continuation)
        case task(TaskID, AsyncStream<TaskItem?>.Continuation)
        case keepsOpenSubtasks(AsyncStream<Bool>.Continuation)
        case groupsTodayByDayPart(AsyncStream<Bool>.Continuation)
        case offersTimeSectors(AsyncStream<Bool>.Continuation)
        case workspaces(AsyncStream<[Workspace]>.Continuation)
        case showsMaps(AsyncStream<Bool>.Continuation)
        case noteAppends(TaskID, AsyncStream<[NoteAppend]>.Continuation)
        case team(AsyncStream<Team>.Continuation)
        case ownAvatarVersion(AsyncStream<Int?>.Continuation)
        case assigned(AsyncStream<[TaskItem]>.Continuation)
        case showsOthersTasks(AsyncStream<Bool>.Continuation)
        case appLinks(AsyncStream<AppLinkSettings>.Continuation)
        case dayOrder(AsyncStream<DayOrderSettings>.Continuation)
        case purgedUnsentChanges(AsyncStream<Int>.Continuation)
        case restoreAccessNotice(AsyncStream<RestoreAccessNotice?>.Continuation)
        case stoppedMoveNotice(AsyncStream<StoppedMoveNotice?>.Continuation)
        case undoReach(AsyncStream<Void>.Continuation)
        case refusedStructureChanges(AsyncStream<[RefusedStructureChange]>.Continuation)
    }

    private let latency: Duration
    private let calendar: Calendar
    private let now: @Sendable () -> Date
    /// The account's day start (``Repository/dayStartMinutes``): Today, Upcoming, the
    /// counts and completed today count a time before it as the previous day, as
    /// ``LiveRepository`` does. Fixed for the repository's lifetime.
    public nonisolated let dayStartMinutes: Int

    private var completionVersions: [TaskID: Int64] = [:]
    private var tasks: [TaskID: TaskItem]
    private var projectList: [Project]
    private var sectionList: [ProjectSection]
    private var labelList: [TaskLabel]
    private var placeList: [Place]
    private nonisolated let reminderCache = ReminderSnapshotCache()
    private var reminderRows: [ReminderID: Reminder]
    /// The tasks' comments, tombstones included (issue #159).
    private var commentRows: [CommentID: TaskComment]
    private var log: [CommandID: LogEntry] = [:]
    /// Structure changes (issue #320) and their undos, with their writes.
    private var structureSteps: [CommandID: (writes: [FieldWrite], isUndone: Bool)] = [:]
    /// Projects in the trash (issue #320), hidden from every list.
    private var deletedProjects: [ProjectID: Project] = [:]
    private var projectDeletionDates: [ProjectID: Date] = [:]
    /// Pending note appends by task (issue #321), oldest first.
    private var appendRows: [TaskID: [NoteAppend]] = [:]
    /// The dates each series' rule produces, in place of the server's planning (issue
    /// #221): ``setOccurrenceDates(_:of:)``.
    private var occurrenceDates: [TaskID: [CalendarDay]] = [:]
    /// Occurrence actions and their undos (issue #221).
    private var occurrenceSteps: [CommandID: OccurrenceStep] = [:]
    /// Commands stored locally but not yet "synced", in order (the outbox).
    private var outbox: [Command] = []
    private var failedTasks: [TaskID: AppError] = [:]
    private var rejectedTasks: [TaskID: String] = [:]
    /// What the "server" refused, with the user's values (``rejectedChange(of:)``).
    private var refusedChanges: [TaskID: RejectedChange] = [:]
    /// Tasks with unsent changes deleted by ``simulatePurge(of:)`` since the notice was
    /// last dismissed (``purgedUnsentChanges()``).
    private var purgedUnsentCount = 0
    /// What ``simulateRestoreAccessLoss(_:)`` scripted (``restoreAccessNotice()``, issue #81).
    private var restoreAccess: RestoreAccessNotice?
    /// What ``simulateWithheld(_:of:showing:)`` scripted (``withheldKeys(of:)``, issue #81).
    private var withheldTasks: [TaskID: Set<String>] = [:]
    /// What ``simulateStoppedMove(_:)`` scripted (``stoppedMoveNotice()``, issue #81).
    private var stoppedMove: StoppedMoveNotice?
    /// What ``simulateRefusal(_:)`` scripted (``refusedStructureChanges()``, issue #26).
    private var refusedStructure: [RefusedStructureChange] = []
    /// Final states of commands that left the outbox, or never entered it (issue #75).
    private var commandOutcomes: [CommandID: CommandSyncState] = [:]
    private var isOffline = false
    private var failure: Failure?
    #if DEBUG
    private var heldCreate: HeldCreate?
    #endif
    private var lastSyncedAt: Date?
    private var lastError: AppError?
    /// The account's `user_prefs.week_start` (``setWeekStart(_:)``).
    private var accountWeekStart: WeekStart
    /// The account's `user_prefs.complete_subtasks` is `"keep"` (``setKeepsOpenSubtasks(_:)``).
    private var accountKeepsOpenSubtasks: Bool
    /// The account's `user_prefs.day_parts` is `"on"` (``setGroupsTodayByDayPart(_:)``).
    private var accountGroupsTodayByDayPart = false
    /// The account's day order (``setDayOrder(_:)``, issue #390).
    private var accountDayOrder = DayOrderSettings.none
    /// The account's `user_prefs.time_sectors` is `"on"` (``setOffersTimeSectors(_:)``).
    private var accountOffersTimeSectors = false
    /// The account's workspaces (``setWorkspaces(_:)``, issue #196).
    private var workspaceList: [Workspace]
    /// The account's ID and shared projects (``setTeam(_:)``, issue #159).
    private var teamValue: Team
    /// Invented profile pictures by account (``setAvatar(_:version:of:)``, issue #397).
    private var avatarPictures: [UserID: (version: Int, data: Data)] = [:]
    /// The account's `user_prefs.today_assignees` is `"all"` (``setShowsOthersTasks(_:)``,
    /// issue #159).
    private var accountShowsOthersTasks = false
    /// The account's list of apps whose links may open, and this device's choices about it
    /// (``setAppLinks(_:)``, issue #120).
    private var accountAppLinks = AppLinkSettings.none

    /// The account's `user_prefs.maps` is not `"off"` (``setShowsMaps(_:)``).
    private var accountShowsMaps = true
    /// The server's places, in place of its map provider (``setPlaceSearchCatalog(_:)``).
    private var placeSearchCatalog: [PlaceSearchResult] = []
    /// A scripted search failure (``setPlaceSearchFailure(_:)``).
    private var placeSearchFailure: PlaceSearchError?
    /// Every query ``searchPlaces(_:language:)`` sent to the "server", in order.
    public private(set) var searchedPlaceQueries: [String] = []
    private var observers: [UUID: Observer] = [:]
    /// ``dayChanges()``'s subscribers (``simulateDayChange()``).
    private nonisolated let dayChangeSignal = ChangeSignal()

    /// - Parameters:
    ///   - projects: initial projects, for example from `OpenTodoFixtures`.
    ///   - tasks: initial tasks; all start as synced.
    ///   - sections: the projects' sections, tombstones included (hidden). Structure
    ///     commands change them (issue #320).
    ///   - labels: the labels, tombstones included (hidden). Structure commands change
    ///     them like `sections`.
    ///   - places: the saved locations, tombstones included (hidden). Read-only like
    ///     `sections` (WP-45).
    ///   - reminders: the tasks' reminders, tombstones included (hidden), every kind.
    ///     Location reminders change with the reminder commands (WP-45).
    ///   - comments: the tasks' comments, tombstones included (issue #159). They change
    ///     with the comment commands.
    ///   - latency: simulated delay before each write applies.
    ///   - calendar: the user's calendar and time zone, used for Today, Upcoming and
    ///     the counts.
    ///   - now: the clock. Inject a fixed date for deterministic tests and previews.
    ///   - weekStart: the account's `user_prefs.week_start` (``weekStart()``); change it
    ///     with ``setWeekStart(_:)`` as if another device had.
    ///   - dayStartMinutes: the account's `user_prefs.day_start` in minutes after midnight
    ///     (0…360; ``dayStartMinutes``).
    ///   - keepsOpenSubtasks: the account keeps open subtasks when their parent is
    ///     completed (``keepsOpenSubtasks()``); change it with ``setKeepsOpenSubtasks(_:)``
    ///     as if another device had.
    public init(
        projects: [Project] = [],
        tasks: [TaskItem] = [],
        sections: [ProjectSection] = [],
        labels: [TaskLabel] = [],
        places: [Place] = [],
        reminders: [Reminder] = [],
        comments: [TaskComment] = [],
        latency: Duration = .zero,
        calendar: Calendar = .autoupdatingCurrent,
        now: @escaping @Sendable () -> Date = { Date() },
        weekStart: WeekStart = .system,
        dayStartMinutes: Int = 0,
        keepsOpenSubtasks: Bool = false,
        workspaces: [Workspace] = [],
        team: Team = .none
    ) {
        self.workspaceList = workspaces
        self.teamValue = team
        self.dayStartMinutes = min(max(dayStartMinutes, 0), 6 * 60)
        self.accountWeekStart = weekStart
        self.accountKeepsOpenSubtasks = keepsOpenSubtasks
        self.projectList = projects
        self.sectionList = sections
        self.labelList = labels
        self.placeList = places
        self.reminderRows = Dictionary(reminders.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.commentRows = Dictionary(comments.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        self.tasks = Dictionary(
            tasks.map { task in
                var task = task
                task.syncState = .synced
                return (task.id, task)
            },
            uniquingKeysWith: { first, _ in first }
        )
        self.latency = latency
        self.calendar = calendar
        self.now = now
        self.lastSyncedAt = now()
    }

    // MARK: - Simulation controls

    /// Goes offline or back online. Going online "syncs" every pending change that
    /// has not failed.
    public func setOffline(_ offline: Bool) {
        isOffline = offline
        if !offline { flush() }
        notify()
    }

    /// Sets or clears (`nil`) the simulated failure.
    public func setFailure(_ failure: Failure?) {
        self.failure = failure
        if failure == nil { lastError = nil }
        notify()
    }

    #if DEBUG
    private struct HeldCreate {
        var release: @Sendable () async throws -> Void
        var ended: @Sendable () -> Void
    }

    /// Holds the next new task before it is stored, until `release` returns. When `release`
    /// throws, nothing is stored and the create fails with that error. `ended` is called after
    /// either. Every other write goes on meanwhile, also a second create of the same task.
    package func holdNextCreate(
        until release: @escaping @Sendable () async throws -> Void, ended: @escaping @Sendable () -> Void
    ) {
        heldCreate = HeldCreate(release: release, ended: ended)
    }
    #endif

    /// The day has moved on, as at the account's day start: the lists are recomputed with
    /// the clock's `now` and ``dayChanges()`` yields, also when no list changes. Move the
    /// injected clock first.
    public func simulateDayChange() {
        notify()
        dayChangeSignal.signal()
    }

    /// Sets the account's week start, as if it had been changed in the web app and synced.
    public func setWeekStart(_ weekStart: WeekStart) {
        accountWeekStart = weekStart
        notify()
    }

    /// Sets the account's `complete_subtasks` choice (`true`: `"keep"`): Settings' switch
    /// (``Repository/setKeepsOpenSubtasks(_:)``), and in tests a change made in the web
    /// app and synced.
    public func setKeepsOpenSubtasks(_ keeps: Bool) {
        accountKeepsOpenSubtasks = keeps
        notify()
    }

    /// Turns the account's day parts on or off (`user_prefs.day_parts` `"on"` or not), as
    /// if it had been changed in the web app and synced (WP-27c). Off by default.
    public func setGroupsTodayByDayPart(_ on: Bool) {
        accountGroupsTodayByDayPart = on
        notify()
    }

    /// Sets the account's day order (`user_prefs.today_sort_by`, `today_sort_dir`,
    /// `today_manual_order`, `upcoming_sort_by` and `upcoming_sort_dir`), as if it had been changed in the web app and synced (issue
    /// #390). Nothing stored by default.
    public func setDayOrder(_ settings: DayOrderSettings) {
        accountDayOrder = settings
        notify()
    }

    /// The account's day order as stored now.
    public func dayOrderSnapshot() -> DayOrderSettings { accountDayOrder }

    /// Turns the account's time sectors on or off (`user_prefs.time_sectors` `"on"` or
    /// not), as if it had been changed in the web app and synced (issue #166). Off by
    /// default.
    public func setOffersTimeSectors(_ on: Bool) {
        accountOffersTimeSectors = on
        notify()
    }

    /// Replaces the account's workspaces, as if a sync exchange had listed others (issue
    /// #196).
    public func setWorkspaces(_ workspaces: [Workspace]) {
        workspaceList = workspaces
        notify()
    }

    /// Archives or restores one project, as if another device had (issue #418). The app's
    /// own change is ``StructureIntent/archiveProject(_:)``, with the sub-projects.
    public func setArchived(_ isArchived: Bool, of projectID: ProjectID) {
        guard let index = projectList.firstIndex(where: { $0.id == projectID }) else { return }
        projectList[index].isArchived = isArchived
        notify()
    }

    /// Gives a project, section or label `name`, as if a sync had brought another device's
    /// name (issue #32): an end-to-end encrypted one, for example. Nothing is recorded for
    /// undo. Another entity kind, or an ID this repository does not hold, is ignored.
    package func receiveName(_ name: String, of entity: StructureEntity, _ id: String) {
        let known =
            switch entity {
            case .project: projectList.contains { $0.id.rawValue == id } || deletedProjects[ProjectID(id)] != nil
            case .section: sectionList.contains { $0.id.rawValue == id }
            case .label: labelList.contains { $0.id.rawValue == id }
            case .task, .note, .userPreferences, .comment: false
            }
        guard known else { return }
        apply([FieldWrite(entity, id, "name", .string(name), previous: nil)])
        notify()
    }

    /// Sets the user's role in shared projects, as if a sync exchange had listed these
    /// memberships: each project's membership in ``team()`` gets the role (`nil`: listed
    /// without one), keeping its owner and members; a project not given keeps its own.
    public func setProjectRights(_ rights: [ProjectID: ProjectRights]) {
        for (project, right) in rights.sorted(by: { $0.key < $1.key }) where right.isShared {
            let role = right.role.map { ProjectRole($0) }
            if let index = teamValue.memberships.firstIndex(where: { $0.projectID == project }) {
                teamValue.memberships[index].role = role
            } else {
                teamValue.memberships.append(ProjectMembership(projectID: project, role: role))
            }
        }
        notify()
    }

    /// Sets a task's pending note appends (``noteAppends(of:)``), as if another plain-text
    /// writer had added them.
    public func setNoteAppends(_ appends: [NoteAppend], of taskID: TaskID) {
        appendRows[taskID] = appends
        notify()
    }

    /// Replaces a stored task with `task`, as if a sync had brought another device's
    /// revision of it (issue #27): a note saved there, or a note that became a document
    /// (``TaskServerFacts/hasNoteDocument``), which no command of this client writes.
    /// Nothing is queued for sending. A task this repository does not hold is ignored.
    public func receiveRevision(_ task: TaskItem) {
        guard tasks[task.id] != nil else { return }
        store(task, for: task.id)
        refreshSyncState(of: task.id)
        notify()
    }

    /// Replaces the account's ID and shared projects, as if a sync exchange had listed other
    /// memberships (issue #159).
    public func setTeam(_ team: Team) {
        teamValue = team
        notify()
    }

    /// Gives the account `user` the profile picture `data` at `version`, as if the server
    /// had one (issue #397); `nil` takes it away. ``avatar(of:version:)`` answers with it
    /// for that version and for an unknown one. Use invented images only.
    public func setAvatar(_ data: Data?, version: Int = 1, of user: UserID) {
        avatarPictures[user] = data.map { (version, $0) }
        notify()
    }

    /// Sets the account's "Show tasks assigned to others" (`user_prefs.today_assignees`
    /// `"all"` or not): the lists' menu switch (``Repository/setShowsOthersTasks(_:)``), and
    /// in tests a change made in the web app and synced (issue #159). Off by default.
    /// `async throws` like the requirement, so that a call on this type never picks the
    /// protocol's default.
    public func setShowsOthersTasks(_ shows: Bool) async throws {
        accountShowsOthersTasks = shows
        notify()
    }

    /// Sets which links to other apps may open, as if another device had (issue #120).
    /// Nothing is allowed until then.
    public func setAppLinks(_ settings: AppLinkSettings) {
        accountAppLinks = settings
        notify()
    }

    public func changeAppLinks(_ change: AppLinkChange) async throws {
        let next = accountAppLinks.applying(change)
        switch change {
        case .allow, .remove:
            guard accountAppLinks.isEditable else { throw StructureError.notAllowed }
            if case let .allow(entry) = change, !next.entries.contains(entry) { throw AppLinkEntryProblem.full }
        case .stopAsking, .askAgain, .forgetRemoved:
            break
        }
        setAppLinks(next)
    }

    /// Sets the account's maps switch (`user_prefs.maps` is not `"off"`) as if another
    /// device had (issue #93).
    public func setShowsMaps(_ on: Bool) {
        accountShowsMaps = on
        notify()
    }

    /// Sets the places the "server's" search finds (issue #93): a result is found when its
    /// name or address contains the query, ignoring case and diacritics, at most five, in
    /// the catalogue's order. Empty by default: nothing is found.
    public func setPlaceSearchCatalog(_ catalog: [PlaceSearchResult]) {
        placeSearchCatalog = catalog
    }

    /// Makes every place search fail with `error` (`nil` clears it).
    public func setPlaceSearchFailure(_ error: PlaceSearchError?) {
        placeSearchFailure = error
    }

    /// All tasks except tombstones, including completed ones, in list order.
    public func allTasks() -> [TaskItem] {
        tasks.values.filter { !$0.isDeleted }.sortedForList()
    }

    /// The task with `id`, if it exists (tombstones included), at once: for tests. The
    /// observable read of the ``Repository`` protocol has the same name and returns a
    /// stream; it never includes deleted tasks.
    public func task(_ id: TaskID) -> TaskItem? {
        tasks[id]
    }

    /// The reminder with `id`, if it exists (tombstones included).
    public func reminder(_ id: ReminderID) -> Reminder? {
        reminderRows[id]
    }

    /// The commands waiting to be synced, oldest first.
    public func pendingCommands() -> [Command] {
        outbox
    }

    // MARK: - Repository: writes

    @discardableResult
    public func perform(_ command: Command) async throws -> CommandID {
        #if DEBUG
        if case .create = command, let held = heldCreate {
            heldCreate = nil
            defer { held.ended() }
            try await held.release()
            return try await perform(command)
        }
        #endif
        if log[command.id] != nil || occurrenceSteps[command.id] != nil { return command.id }
        // Issue #221: completing an open series is an occurrence action.
        if let action = try occurrenceAction(for: command) { return try await actOnOccurrence(action) }
        try await simulateLatency()
        if log[command.id] != nil { return command.id }
        try checkThrowingFailure()
        if case let .update(_, taskID, changes) = command, let review = changes.scheduleReview {
            try review.check(task: tasks[taskID], due: changes.due) { reminderRows[$0] }
        }
        // A viewer's project, as the live repository.
        if let refusal = teamValue.refusal(for: command, current: tasks[command.taskID]) {
            throw CommandError.unsupported(command.taskID, refusal)
        }
        // A move into another sharing scope is a copy plus tombstones (issue #334), as the
        // live repository does it.
        if case let .move(_, taskID, _, to) = command,
            teamValue.isMoveAcrossSharing(command, current: tasks[command.taskID])
        {
            return try await perform(StructureCommand(.moveTaskAcrossScopes(taskID, to: to), id: command.id))
        }
        // A due date brings a task back from Someday, and dating a task clears its time
        // sector, judged on the stored task (``Command/resolved(current:)``).
        let resolved = command.resolved(current: tasks[command.taskID])
        try applyAndEnqueue(resolved)
        log[command.id] = LogEntry(command: resolved)
        notify()
        return command.id
    }

    @discardableResult
    public func undo(_ commandID: CommandID) async throws -> CommandID {
        if occurrenceSteps[commandID] != nil { return try await undoOccurrenceStep(commandID) }
        if structureSteps[commandID] != nil { return try await undoStructure(commandID) }
        return try await undoTaskCommand(commandID) { _, _ in }
    }

    /// Validate the current row and permissions on the actor after simulated latency,
    /// before changing the row, the log or the queue.
    @discardableResult
    package func undoTaskCommand(
        _ commandID: CommandID, validating validate: @Sendable (TaskItem?, Team) throws -> Void
    ) async throws -> CommandID {
        guard let entry = log[commandID] else { throw CommandError.unknownCommand(commandID) }
        guard !entry.isUndone else { throw CommandError.alreadyUndone(commandID) }
        try await simulateLatency()
        guard log[commandID]?.isUndone == false else { throw CommandError.alreadyUndone(commandID) }
        try checkThrowingFailure()

        // A fresh ID, so a later redo is never mistaken for the original by the server.
        let inverse = entry.command.inverse.withID(.generate())
        let current = tasks[inverse.taskID]
        try validate(current, teamValue)
        let updated = try inverse.apply(to: current, at: now())
        let reminder = try inverse.applyToReminder(inverse.reminderID.flatMap { reminderRows[$0] }, at: now())
        if let reminder { reminderRows[reminder.id] = reminder }
        let comment = try inverse.applyToComment(inverse.commentID.flatMap { commentRows[$0] }, at: now())
        if let comment { commentRows[comment.id] = comment }

        if let index = outbox.firstIndex(where: { $0.id == commandID }) {
            // Not synced yet: cancel the pending operation instead of sending both.
            outbox.remove(at: index)
            commandOutcomes[commandID] = .cancelled
            // The inverse has nothing to send.
            commandOutcomes[inverse.id] = .confirmed
            store(updated, for: inverse.taskID)
            if !outbox.contains(where: { $0.taskID == inverse.taskID }) {
                failedTasks[inverse.taskID] = nil
            }
            refreshSyncState(of: inverse.taskID)
        } else {
            store(updated, for: inverse.taskID)
            enqueue(inverse)
        }
        log[commandID]?.isUndone = true
        log[inverse.id] = LogEntry(command: inverse)
        notify()
        return inverse.id
    }

    // MARK: - Repository: structure (issue #320) and note appends (issue #321)

    /// Plans the change like ``LiveRepository`` (``StructurePlanner``) and applies its
    /// writes to the rows; nothing is sent.
    @discardableResult
    public func perform(_ command: StructureCommand) async throws -> CommandID {
        if structureSteps[command.id] != nil { return command.id }
        try await simulateLatency()
        if structureSteps[command.id] != nil { return command.id }
        try checkThrowingFailure()
        var parents: [String: String] = [:]
        for task in tasks.values where !task.isDeleted {
            if let parent = task.parentID { parents[task.id.rawValue] = parent.rawValue }
        }
        let snapshot = StructureSnapshot(
            projects: projectList, sections: sectionList.filter { $0.deletedAt == nil },
            labels: labelList.filter { !$0.isDeleted },
            tasks: tasks.values.filter { !$0.isDeleted }, team: teamValue,
            taskRecords: tasks.values.sorted { $0.id < $1.id }.map(Self.record), taskParents: parents,
            dayOrder: accountDayOrder,
            openDayOrderTasks: Set(
                accountDayOrder.order.filter { id in
                    tasks[TaskID(id)].map { !$0.isDeleted && !$0.isCompleted } ?? false
                }))
        let writes = try StructurePlanner.plan(command.intent, in: snapshot, now: now())
        apply(writes)
        structureSteps[command.id] = (writes, false)
        notify()
        return command.id
    }

    private func undoStructure(_ commandID: CommandID) async throws -> CommandID {
        guard let step = structureSteps[commandID] else { throw CommandError.unknownCommand(commandID) }
        guard !step.isUndone else { throw CommandError.alreadyUndone(commandID) }
        let inverse = StructurePlanner.inverse(of: step.writes, now: now())
        guard !inverse.isEmpty else { throw StructureError.nothingToUndo }
        // Issue #32: an undo or redo never writes over a name that arrived encrypted since.
        if inverse.contains(where: { $0.changesProtectedName(from: storedName(of: $0)) }) {
            throw StructureError.protectedName
        }
        apply(inverse)
        structureSteps[commandID]?.isUndone = true
        let inverseID = CommandID.generate()
        structureSteps[inverseID] = (inverse, false)
        notify()
        return inverseID
    }

    /// The name stored now of the project, section or label `write` is about.
    private func storedName(of write: FieldWrite) -> String? {
        switch write.entity {
        case .project: (projectList.first { $0.id.rawValue == write.id } ?? deletedProjects[ProjectID(write.id)])?.name
        case .section: sectionList.first { $0.id.rawValue == write.id }?.name
        case .label: labelList.first { $0.id.rawValue == write.id }?.name
        case .task, .note, .userPreferences, .comment: nil
        }
    }

    /// Applies structure writes to the rows.
    private func apply(_ writes: [FieldWrite]) {
        for write in writes {
            switch write.entity {
            case .project: applyProject(write)
            case .section: applySection(write)
            case .label: applyLabel(write)
            case .task: applyTask(write)
            case .note, .comment: break
            case .userPreferences: applyPreference(write)
            }
        }
    }

    /// The day order's fields (issue #390); other preferences are not structure writes.
    private func applyPreference(_ write: FieldWrite) {
        switch (write.field, write.value) {
        case let ("today_manual_order", .strings(order)): accountDayOrder.order = order
        case let ("today_sort_by", .string(sortBy)): accountDayOrder.sortBy = sortBy
        case let ("today_sort_dir", .string(direction)): accountDayOrder.sortDirection = direction
        case let ("upcoming_sort_by", .string(sortBy)): accountDayOrder.upcomingSortBy = sortBy
        case let ("upcoming_sort_dir", .string(direction)): accountDayOrder.upcomingSortDirection = direction
        default: break
        }
    }

    private func applyProject(_ write: FieldWrite) {
        let id = ProjectID(write.id)
        if write.field == "deleted_at" {
            if case .null = write.value {
                if let project = deletedProjects.removeValue(forKey: id) { projectList.append(project) }
                projectDeletionDates[id] = nil
            } else if case let .milliseconds(date) = write.value {
                if let index = projectList.firstIndex(where: { $0.id == id }) {
                    deletedProjects[id] = projectList.remove(at: index)
                }
                projectDeletionDates[id] = Date(timeIntervalSince1970: Double(date) / 1_000)
            }
            return
        }
        var project = projectList.first { $0.id == id } ?? deletedProjects[id] ?? Project(id: id, name: "")
        switch (write.field, write.value) {
        case let ("name", .string(name)): project.name = name
        case let ("color", .string(color)): project.color = color
        case let ("position", .number(position)): project.position = position
        case let ("parent_id", .string(parent)): project.parentID = ProjectID(parent)
        case ("parent_id", .null): project.parentID = nil
        case let ("archived", .bool(isArchived)): project.isArchived = isArchived
        case let ("workspace_id", .string(workspace)): project.workspaceID = WorkspaceID(workspace)
        default: break
        }
        if deletedProjects[id] != nil {
            deletedProjects[id] = project
        } else if let index = projectList.firstIndex(where: { $0.id == id }) {
            projectList[index] = project
        } else {
            projectList.append(project)
        }
    }

    private func applySection(_ write: FieldWrite) {
        let id = SectionID(write.id)
        let index = sectionList.firstIndex { $0.id == id }
        var section = index.map { sectionList[$0] } ?? ProjectSection(id: id, name: "", projectID: ProjectID(""))
        switch (write.field, write.value) {
        case let ("name", .string(name)): section.name = name
        case let ("project_id", .string(project)): section.projectID = ProjectID(project)
        case let ("position", .number(position)): section.position = position
        case let ("deleted_at", .milliseconds(milliseconds)):
            section.deletedAt = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        case ("deleted_at", .null): section.deletedAt = nil
        default: break
        }
        if let index { sectionList[index] = section } else { sectionList.append(section) }
    }

    private func applyLabel(_ write: FieldWrite) {
        let id = LabelID(write.id)
        let index = labelList.firstIndex { $0.id == id }
        var label = index.map { labelList[$0] } ?? TaskLabel(id: id, name: "")
        switch (write.field, write.value) {
        case let ("name", .string(name)): label.name = name
        case let ("color", .string(color)): label.color = color
        case let ("position", .number(position)): label.position = position
        case let ("deleted_at", .milliseconds(milliseconds)):
            label.deletedAt = Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
        case ("deleted_at", .null): label.deletedAt = nil
        case let ("workspace_id", .string(workspace)): label.workspaceID = WorkspaceID(workspace)
        default: break
        }
        if let index { labelList[index] = label } else { labelList.append(label) }
    }

    private func applyTask(_ write: FieldWrite) {
        let id = TaskID(write.id)
        // A copy across sharing scopes (issue #334) starts as a new task.
        var task = tasks[id] ?? TaskItem(id: id, title: "", createdAt: now())
        switch (write.field, write.value) {
        case ("section_id", .null): task.sectionID = nil
        case let ("section_id", .string(section)): task.sectionID = SectionID(section)
        case let ("labels", .strings(labels)): task.labelIDs = labels.map { LabelID($0) }
        case let (field, value):
            guard let field = TaskField(rawValue: field) else { break }
            try? field.apply(LocalStructure.value(value), to: &task)
        }
        tasks[id] = task
    }

    /// A task as a stored record: the value of each modelled field (issue #334).
    private static func record(_ task: TaskItem) -> EntityRecord {
        var fields: [String: Data] = [:]
        for field in TaskField.allCases { fields[field.rawValue] = field.value(of: task) }
        return EntityRecord(id: task.id.rawValue, fields: fields)
    }

    // MARK: - Repository: Trash (issue #368)

    /// The projects, live and deleted, with the user's rights from the memberships of
    /// ``team()``, like ``LiveRepository``.
    private var trashContents: TrashContents {
        let projects = projectList.map { ($0, nil as Date?) }
            + deletedProjects.values.map { ($0, projectDeletionDates[$0.id]) }
        return TrashContents(projects: projects, team: teamValue, sections: sectionList)
    }

    public nonisolated func trash() -> AsyncStream<[TrashItem]> {
        observe { .trash($0) }.mapDistinct { $0 }
    }

    public func restore(_ item: TrashItem.ID) async throws {
        try await simulateLatency()
        try checkThrowingFailure()
        let contents = trashContents
        switch item {
        case let .project(id):
            guard contents.projects[id] != nil else { throw TrashRestoreError.unavailable }
            guard contents.canRestoreProject(id) else { throw TrashRestoreError.forbidden }
            guard let date = projectDeletionDates[id] else { return }
            // The project's own tombstone only, like ``LiveRepository``: a shared project's
            // tasks stay deleted.
            applyProject(FieldWrite(.project, id.rawValue, "deleted_at", .null, previous: .date(date)))
        case let .task(id):
            guard let root = tasks[id], !TrashContents.isUndoneOccurrence(root) else { throw TrashRestoreError.unavailable }
            guard contents.canRestoreTask(root) else { throw TrashRestoreError.forbidden }
            guard root.isDeleted else { return }
            let subtree = TrashContents.subtree(of: root, among: Array(tasks.values))
            let toInbox = contents.goesToInbox(root)
            let copies = contents.restoresCopy(root)
            let ids = Dictionary(uniqueKeysWithValues: subtree.map { ($0.id, copies ? TaskID.generate() : $0.id) })
            for var task in subtree {
                guard let restoredID = ids[task.id] else { continue }
                task.id = restoredID
                task.deletedAt = nil
                if toInbox {
                    task.projectID = nil
                    task.workspaceID = copies ? nil : root.projectID.flatMap { contents.projects[$0]?.project.workspaceID }
                }
                if let sectionID = task.sectionID, toInbox || !contents.hasOriginalSection(sectionID, of: task) {
                    task.sectionID = nil
                }
                if let parentID = task.parentID {
                    if let restoredParent = ids[parentID] {
                        task.parentID = restoredParent
                    } else if toInbox || tasks[parentID]?.isDeleted != false {
                        task.parentID = nil
                    }
                }
                tasks[task.id] = task
            }
        }
        notify()
    }

    public nonisolated func noteAppends(of taskID: TaskID) -> AsyncStream<[NoteAppend]> {
        observe { .noteAppends(taskID, $0) }
    }

    /// Adds the append to ``noteAppends(of:)`` as pending; nothing is sent.
    public func appendToNote(_ taskID: TaskID, text: String, appendID: String) async throws {
        let text = try NoteAppend.validated(text)
        try await simulateLatency()
        try checkThrowingFailure()
        guard let task = tasks[taskID], !task.isDeleted else { throw NoteAppendError.notFound }
        if task.areNotesEncrypted || task.isTitleEncrypted { throw NoteAppendError.encrypted }
        if !teamValue.canWriteTasks(in: task.projectID) { throw NoteAppendError.notAllowed }
        guard appendRows[taskID]?.contains(where: { $0.id == appendID }) != true else { return }
        appendRows[taskID, default: []].append(NoteAppend(id: appendID, text: text, isPending: true))
        notify()
    }

    /// What the "server" refused of the task's changes, with the user's values; `nil`
    /// when nothing (issue #299).
    public func rejectedChange(of taskID: TaskID) async throws -> RejectedChange? {
        guard let reason = rejectedTasks[taskID], let task = tasks[taskID] else { return nil }
        return refusedChanges[taskID]
            ?? RejectedChange(taskID: taskID, reason: reason, fields: [], current: task, attempted: task)
    }

    /// "Keep Server's Version": forgets the refusal; the task already shows the "server's"
    /// values (issue #299).
    public func discardRejectedChanges(of taskID: TaskID) async throws {
        try checkThrowingFailure()
        rejectedTasks[taskID] = nil
        refusedChanges[taskID] = nil
        refreshSyncState(of: taskID)
        notify()
    }

    /// Tasks with unsent changes deleted by ``simulatePurge(of:)`` since the last
    /// ``dismissPurgedUnsentChanges()``, without repeats (issue #299).
    public nonisolated func purgedUnsentChanges() -> AsyncStream<Int> {
        observe { .purgedUnsentChanges($0) }.mapDistinct { $0 }
    }

    public func dismissPurgedUnsentChanges() async {
        purgedUnsentCount = 0
        notify()
    }

    public nonisolated func restoreAccessNotice() -> AsyncStream<RestoreAccessNotice?> {
        observe { .restoreAccessNotice($0) }.mapDistinct { $0 }
    }

    public func dismissRestoreAccessNotice(_ id: RestoreAccessNotice.ID) async {
        if restoreAccess?.id == id { restoreAccess = nil }
        notify()
    }

    /// Warns as if the "server" had been restored without the account's access to shared
    /// projects (issue #81); `nil` as if they were back. The rows are not touched.
    public func simulateRestoreAccessLoss(_ notice: RestoreAccessNotice?) {
        restoreAccess = notice
        notify()
    }

    public func withheldKeys(of id: TaskID) async throws -> Set<String> { withheldTasks[id] ?? [] }

    /// Keeps the task aside under `keys` with its project, as after a "server" restore that left
    /// the owner unconfirmed (issue #81), or brings it back without keys. `task` is what the
    /// account has under the ID from then on: nothing, another project's task, or its own again.
    public func simulateWithheld(_ keys: Set<String>, of id: TaskID, showing task: TaskItem?) {
        withheldTasks[id] = keys
        tasks[id] = task
        outbox.removeAll { $0.taskID == id }
        notify()
    }

    /// After every change here, whatever it is about.
    public nonisolated func undoReachChanges() -> AsyncStream<Void> { observe { .undoReach($0) } }

    /// The steps about a task that ``simulateWithheld(_:of:showing:)`` took away. With another
    /// task under its ID none: the fixture doesn't know which of the two a step is about.
    public func undosOutOfReach(among steps: Set<CommandID>) async throws -> Set<CommandID> {
        steps.filter { id in
            guard let task = log[id]?.command.taskID, tasks[task] == nil else { return false }
            return withheldTasks[task]?.isEmpty == false
        }
    }

    public func isKeptAway(
        tasks: Set<TaskID>, projects: Set<ProjectID>, since mark: RestoreMark
    ) async throws -> Bool {
        tasks.contains { OpenedTask($0, withheldKeys: withheldTasks[$0] ?? []).isBesideWithheld }
    }

    public func performUnlessKeptAway(
        _ command: Command, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        guard try await !isKeptAway(tasks: [command.taskID], projects: [], since: mark) else { return nil }
        if let opened { return try await perform(command, on: opened) }
        try checkParent(of: command)
        return try await perform(command)
    }

    public func perform(_ command: Command, on opened: OpenedTask) async throws -> CommandID? {
        guard withheldTasks[opened.id] ?? [] == opened.withheldKeys else { return nil }
        try checkParent(of: command)
        return try await perform(command)
    }

    /// As the live repository: no subtask of a task that is gone.
    private func checkParent(of command: Command) throws {
        guard let parent = command.parentOfNewTask, tasks[parent]?.isDeleted != false else { return }
        throw CommandError.taskNotFound(parent)
    }

    public func actOnOccurrenceUnlessKeptAway(
        _ action: OccurrenceAction, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        guard try await !isKeptAway(tasks: [action.seriesID], projects: [], since: mark) else { return nil }
        if let opened { return try await actOnOccurrence(action, on: opened) }
        return try await actOnOccurrence(action)
    }

    public nonisolated func stoppedMoveNotice() -> AsyncStream<StoppedMoveNotice?> {
        observe { .stoppedMoveNotice($0) }.mapDistinct { $0 }
    }

    public func dismissStoppedMoveNotice(_ id: StoppedMoveNotice.ID) async {
        if stoppedMove?.id == id { stoppedMove = nil }
        notify()
    }

    /// Tells the user as if a move between two shared projects had been stopped before its
    /// deletions were sent (issue #81). The rows are not touched.
    public func simulateStoppedMove(_ notice: StoppedMoveNotice) {
        stoppedMove = notice
        notify()
    }

    public nonisolated func refusedStructureChanges() -> AsyncStream<[RefusedStructureChange]> {
        observe { .refusedStructureChanges($0) }.mapDistinct { $0 }
    }

    public func dismissRefusedStructureChange(_ id: CommandID) async {
        refusedStructure.removeAll { $0.id == id }
        notify()
    }

    /// Lists `change` as a change to a project, section or label that the "server"
    /// refused (issue #26). The rows are not touched: they already show what the server has.
    public func simulateRefusal(_ change: RefusedStructureChange) {
        refusedStructure.append(change)
        notify()
    }

    /// Deletes a task for good, as if the server had purged it or its shared project had
    /// left the account (issue #299): its row and its unsent changes go; a task that had
    /// unsent changes (queued, failed or refused) counts in ``purgedUnsentChanges()``.
    public func simulatePurge(of taskID: TaskID) {
        guard tasks[taskID] != nil else { return }
        let hadChanges =
            outbox.contains { $0.taskID == taskID } || failedTasks[taskID] != nil || rejectedTasks[taskID] != nil
        tasks[taskID] = nil
        outbox.removeAll { $0.taskID == taskID }
        failedTasks[taskID] = nil
        rejectedTasks[taskID] = nil
        refusedChanges[taskID] = nil
        reminderRows = reminderRows.filter { $0.value.taskID != taskID }
        if hadChanges { purgedUnsentCount += 1 }
        notify()
    }

    public func retryFailed() async {
        guard !failedTasks.isEmpty else { return }
        if case let .failingSync(error) = failure {
            lastError = error
        } else {
            failedTasks.removeAll()
            lastError = nil
            if !isOffline { flush() }
            for id in Set(outbox.map(\.taskID)) { refreshSyncState(of: id) }
        }
        notify()
    }

    // MARK: - Occurrences (issue #221)

    /// An occurrence action, or the undo of one (`before` is `nil`).
    private struct OccurrenceStep {
        var action: OccurrenceAction
        /// The tasks the action changed, as they were (`nil`: it created the task).
        var before: [TaskID: TaskItem?]?
        var isUndone = false
    }

    /// Sets the dates the rule of `series` produces, after its current one, in place of
    /// the server's planning: the fixtures never read a rule. A series without dates ends
    /// at its next completion, and its last occurrence cannot be skipped.
    public func setOccurrenceDates(_ dates: [CalendarDay], of series: TaskID) {
        occurrenceDates[series] = dates.sorted()
    }

    /// Completes or skips the current occurrence of a series as the server would, with
    /// the dates of ``setOccurrenceDates(_:of:)``: a completion writes a completed record
    /// of the date (ID `<series>:<date>`) and moves the series to the next date, with its
    /// deadline and start date by the same days; at its end the series completes. A skip
    /// only moves the series. Needs a connection: offline it throws ``AppError/offline``.
    @discardableResult
    public func actOnOccurrence(_ action: OccurrenceAction) async throws -> CommandID {
        if occurrenceSteps[action.id] != nil || log[action.id] != nil { return action.id }
        try await simulateLatency()
        if occurrenceSteps[action.id] != nil || log[action.id] != nil { return action.id }
        try checkThrowingFailure()
        if isOffline { throw AppError.offline }
        let seriesID = action.seriesID
        guard let series = tasks[seriesID], !series.isDeleted else { throw CommandError.taskNotFound(seriesID) }
        guard series.isRecurring, !series.isCompleted else {
            throw CommandError.unsupported(seriesID, .recurringCompletion)
        }
        guard series.due?.date == action.date else {
            throw OpenTodoRefusal(statusCode: 400, code: .notAnOccurrence)
        }
        let next = occurrenceDates[seriesID]?.first { $0 > action.date }
        var before: [TaskID: TaskItem?] = [seriesID: series]
        switch action.kind {
        case .complete:
            guard let next else {
                tasks[seriesID]?.completedAt = action.at
                break
            }
            let recordID = TaskID(seriesID.rawValue + ":" + action.date.description)
            before[recordID] = tasks[recordID]
            var record = series
            record.id = recordID
            record.completedAt = action.at
            record.createdAt = action.at
            record.serverFacts = TaskServerFacts(seriesID: seriesID, occurrenceDate: action.date)
            tasks[recordID] = record
            tasks[seriesID] = Self.moved(series, to: next, at: now())
        case .skip:
            guard let next else { throw OpenTodoRefusal(statusCode: 400, code: .notAnOccurrence) }
            tasks[seriesID] = Self.moved(series, to: next, at: now())
        }
        commandOutcomes[action.id] = .confirmed
        occurrenceSteps[action.id] = OccurrenceStep(action: action, before: before)
        notify()
        return action.id
    }

    /// The occurrence action a `complete` of an open series stands for, or `nil`. A
    /// completion of an occurrence the task no longer stands on is dropped, as the live
    /// repository does (``CommandError/occurrenceMoved(_:)``, C-3).
    private func occurrenceAction(for command: Command) throws -> OccurrenceAction? {
        guard case let .complete(id, taskID, completedAt, _) = command else { return nil }
        if command.missesOccurrence(of: tasks[taskID]) { throw CommandError.occurrenceMoved(taskID) }
        guard let series = tasks[taskID], series.isRecurring, !series.isCompleted, !series.isDeleted else {
            return nil
        }
        guard let date = series.currentOccurrence else { throw CommandError.unsupported(taskID, .recurringCompletion) }
        return OccurrenceAction(id: id, kind: .complete, seriesID: taskID, date: date, at: completedAt)
    }

    /// Undoes an action (its tasks back, a record it created in the Trash, undone), or
    /// redoes one (the undo of its undo sends it again).
    private func undoOccurrenceStep(_ id: CommandID) async throws -> CommandID {
        guard let step = occurrenceSteps[id] else { throw CommandError.unknownCommand(id) }
        guard !step.isUndone else { throw CommandError.alreadyUndone(id) }
        guard let before = step.before else {
            occurrenceSteps[id]?.isUndone = true
            do {
                return try await actOnOccurrence(step.action.withID(.generate()))
            } catch {
                occurrenceSteps[id]?.isUndone = false
                throw error
            }
        }
        try await simulateLatency()
        guard occurrenceSteps[id]?.isUndone == false else { throw CommandError.alreadyUndone(id) }
        try checkThrowingFailure()
        for (taskID, task) in before {
            if let task {
                tasks[taskID] = task
            } else {
                tasks[taskID]?.deletedAt = now()
                tasks[taskID]?.completedAt = nil
                tasks[taskID]?.serverFacts.isSkipped = true
            }
        }
        occurrenceSteps[id]?.isUndone = true
        let undoID = CommandID.generate()
        commandOutcomes[undoID] = .confirmed
        occurrenceSteps[undoID] = OccurrenceStep(action: step.action, before: nil)
        notify()
        return undoID
    }

    /// `series` moved to the occurrence `next`: its due date (time and zone kept), and its
    /// deadline and start date by the same days (``Command/movingSeriesDates(current:)``).
    private static func moved(_ series: TaskItem, to next: CalendarDay, at now: Date) -> TaskItem {
        var edited = series
        edited.due?.date = next
        guard let command = Command.update(series, to: edited), let moved = try? command.apply(to: series, at: now)
        else { return edited }
        return moved
    }

    // MARK: - Repository: reads

    public nonisolated func today() -> AsyncStream<TodayBuckets> {
        observe { .today($0) }
    }

    public nonisolated func todayAhead(days: Int) -> AsyncStream<TodayAhead> {
        observe { .todayAhead(days, $0) }.mapDistinct { $0 }
    }

    public nonisolated func upcoming() -> AsyncStream<[UpcomingDay]> {
        observe { .upcoming($0) }
    }

    public nonisolated func openTaskCounts() -> AsyncStream<OpenTaskCounts> {
        observe { .counts($0) }
    }

    public nonisolated func completedTaskCounts() -> AsyncStream<[ProjectID: Int]> {
        observe { .completedCounts($0) }
    }

    public nonisolated func inbox() -> AsyncStream<[TaskItem]> {
        observe { .inbox($0) }
    }

    public nonisolated func planned() -> AsyncStream<[TaskItem]> {
        observe { .planned($0) }
    }

    public nonisolated func projects() -> AsyncStream<[Project]> {
        observe { .projects($0) }
    }

    public nonisolated func project(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        observe { .project(id, $0) }
    }

    public nonisolated func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> {
        observe { .sections(projectID, $0) }
    }

    public nonisolated func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]> {
        observe { .groupedProject(id, $0) }
    }

    public nonisolated func labels() -> AsyncStream<[TaskLabel]> {
        observe { .labels($0) }
    }

    public nonisolated func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        observe { .labelTasks(id, $0) }
    }

    public nonisolated func places() -> AsyncStream<[Place]> {
        observe { .places($0) }
    }

    public nonisolated var reminderRevision: UInt64 { reminderCache.revision }

    public nonisolated func reminderChanges() -> AsyncStream<Void> { reminderCache.changes() }

    public func reminderSnapshot() -> ReminderSnapshot {
        reminderCache.snapshot {
            ReminderSnapshot.collect(
                reminderRows.values, task: { id in tasks[id].flatMap { isListed($0) ? $0 : nil } },
                project: { id in projectList.first { $0.id == id } },
                place: { id in placeList.first { $0.id == id && !$0.isDeleted } })
        }
    }

    public nonisolated func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]> {
        observe { .reminders(taskID, $0) }
    }

    public nonisolated func subtaskRows() -> AsyncStream<[TaskItem]> {
        observe { .subtaskRows($0) }
    }

    public nonisolated func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> {
        observe { .subtasks(taskID, $0) }
    }

    public nonisolated func subtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        observe { .subtaskChecklist(taskID, $0) }
    }

    public nonisolated func comments(of taskID: TaskID) -> AsyncStream<[TaskComment]> {
        observe { .comments(taskID, $0) }
    }

    /// The task, open or completed, until it is deleted (then `nil`), without repeats.
    ///
    /// Disfavoured, so that `await fixture.task(id)` in tests keeps meaning the stored task
    /// (the synchronous helper above); through `any Repository`, and wherever a stream is
    /// expected, this is the one used.
    @_disfavoredOverload
    public nonisolated func task(_ id: TaskID) -> AsyncStream<TaskItem?> {
        observe { .task(id, $0) }.mapDistinct { $0 }
    }

    /// The value of ``setKeepsOpenSubtasks(_:)`` (or the initializer's), without repeats.
    public nonisolated func keepsOpenSubtasks() -> AsyncStream<Bool> {
        observe { .keepsOpenSubtasks($0) }.mapDistinct { $0 }
    }

    /// The value of ``setGroupsTodayByDayPart(_:)`` (`false` until set), without repeats.
    public nonisolated func groupsTodayByDayPart() -> AsyncStream<Bool> {
        observe { .groupsTodayByDayPart($0) }.mapDistinct { $0 }
    }

    /// The value of ``setDayOrder(_:)`` and of the moves made here (nothing stored until
    /// then), without repeats.
    public nonisolated func dayOrder() -> AsyncStream<DayOrderSettings> {
        observe { .dayOrder($0) }.mapDistinct { $0 }
    }

    /// The value of ``setOffersTimeSectors(_:)`` (`false` until set), without repeats.
    public nonisolated func offersTimeSectors() -> AsyncStream<Bool> {
        observe { .offersTimeSectors($0) }.mapDistinct { $0 }
    }

    /// The value of ``setWorkspaces(_:)`` (the initial list until set), without repeats.
    public nonisolated func workspaces() -> AsyncStream<[Workspace]> {
        observe { .workspaces($0) }.mapDistinct { $0 }
    }

    /// The value of ``setTeam(_:)`` (the initial value until set), without repeats.
    /// The copy that took the place of `id` in a move across scopes, or the original again
    /// once that move is undone (issue #334).
    public func replacement(of id: TaskID) async -> TaskID? {
        StructureStep.replacement(of: id, in: Array(structureSteps.values))
    }

    public nonisolated func team() -> AsyncStream<Team> {
        observe { .team($0) }.mapDistinct { $0 }
    }

    /// The picture ``setAvatar(_:version:of:)`` gave `user`, when `version` is its version
    /// or not known; `nil` otherwise.
    public func avatar(of user: UserID, version: Int?) async -> Data? {
        guard let picture = avatarPictures[user], version == nil || version == picture.version else { return nil }
        return picture.data
    }

    /// The version of the picture of ``Team/me``: as ``setAvatar(_:version:of:)`` set it,
    /// else as the memberships list it (`0` without one); `nil` while the account's ID is
    /// unknown. Without repeats.
    public nonisolated func ownAvatarVersion() -> AsyncStream<Int?> {
        observe { .ownAvatarVersion($0) }.mapDistinct { $0 }
    }

    /// The open tasks assigned to ``Team/me`` (empty while it is `nil`), after every change.
    public nonisolated func assignedToMe() -> AsyncStream<[TaskItem]> {
        observe { .assigned($0) }
    }

    /// The value of ``setShowsOthersTasks(_:)`` (`false` until set), without repeats.
    public nonisolated func showsOthersTasks() -> AsyncStream<Bool> {
        observe { .showsOthersTasks($0) }.mapDistinct { $0 }
    }

    /// The value of ``setAppLinks(_:)``, without repeats.
    public nonisolated func appLinks() -> AsyncStream<AppLinkSettings> {
        observe { .appLinks($0) }.mapDistinct { $0 }
    }

    /// The value of ``setShowsMaps(_:)`` (`true` until set), without repeats.
    public nonisolated func showsMaps() -> AsyncStream<Bool> {
        observe { .showsMaps($0) }.mapDistinct { $0 }
    }

    /// Searches ``setPlaceSearchCatalog(_:)`` as the server's map proxy would answer: with
    /// the maps switch off ``PlaceSearchError/mapsOff`` and nothing is sent; offline
    /// ``PlaceSearchError/connection(_:)``; a scripted failure as set. Every query sent is
    /// recorded in ``searchedPlaceQueries``.
    public func searchPlaces(_ query: String, language: String) async throws(PlaceSearchError)
        -> [PlaceSearchResult]
    {
        guard accountShowsMaps else { throw .mapsOff }
        guard !isOffline else { throw .connection(.offline) }
        searchedPlaceQueries.append(query)
        if let placeSearchFailure { throw placeSearchFailure }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let wanted = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return [] }
        return Array(
            placeSearchCatalog.filter {
                $0.name.range(of: wanted, options: options) != nil
                    || $0.address.range(of: wanted, options: options) != nil
            }
            .prefix(5))
    }

    public nonisolated func search(_ text: String) -> AsyncStream<[TaskItem]> {
        observe { .search(text, $0) }
    }

    public nonisolated func status() -> AsyncStream<RepositoryStatus> {
        observe { .status($0) }
    }

    public nonisolated func completedToday() -> AsyncStream<[TaskItem]> {
        observe { .completedToday($0) }
    }

    public nonisolated func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        observe { .completed(scope, limit, $0) }
    }

    /// From the scripted mode: ``CommandSyncState/pending`` while queued (offline),
    /// ``CommandSyncState/failed(_:)`` while its task's sync fails, ``CommandSyncState/confirmed``
    /// once "synced", ``CommandSyncState/rejected(reason:)`` when refused and
    /// ``CommandSyncState/cancelled`` when undone while queued. There is no network, so
    /// never ``CommandSyncState/sent``.
    public nonisolated func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState> {
        observe { .command(id, $0) }.mapDistinct { $0 }
    }

    /// The value of ``setWeekStart(_:)`` (or the initializer's), without repeats.
    public nonisolated func weekStart() -> AsyncStream<WeekStart> {
        observe { .weekStart($0) }.mapDistinct { $0 }
    }

    /// Yields on every ``simulateDayChange()``.
    public nonisolated func dayChanges() -> AsyncStream<Void> {
        dayChangeSignal.stream()
    }

    // MARK: - Queries (also usable directly in tests)

    public func todaySnapshot() -> TodayBuckets {
        TodayBucketing.buckets(for: dayListTasks, now: dayNow(), calendar: calendar)
    }

    public func todayAheadSnapshot(days: Int) -> TodayAhead {
        let later = calendar.date(byAdding: .day, value: days, to: dayNow()) ?? dayNow()
        return TodayAhead(
            tasks: TodayBucketing.buckets(for: dayListTasks, now: later, calendar: calendar).all,
            through: CalendarDay(later, in: calendar))
    }

    public func upcomingSnapshot() -> [UpcomingDay] {
        UpcomingGrouping.days(for: dayListTasks, now: dayNow(), calendar: calendar)
    }

    public func openTaskCountsSnapshot() -> OpenTaskCounts {
        var counts = OpenTaskCounts.counting(
            listedTasks, now: dayNow(), calendar: calendar, archivedProjects: archivedProjectIDs)
        counts.completedProjects = completedTaskCountsSnapshot()
        return counts
    }

    private func completedTaskCountsSnapshot() -> [ProjectID: Int] {
        OpenTaskCounts.completedByProject(
            tasks.values.lazy.filter { task in task.projectID.map { self.deletedProjects[$0] == nil } ?? true })
    }

    public func inboxSnapshot() -> [TaskItem] {
        visibleOpenTasks.filter(\.isInInbox).sortedForList()
    }

    /// ``SectorPlan/isPlanned(_:)`` (issue #188), in list order.
    public func plannedSnapshot() -> [TaskItem] {
        crossProjectOpenTasks.filter(SectorPlan.isPlanned).sortedForList()
    }

    /// The open tasks assigned to ``Team/me`` (issue #159), however they are planned, in list
    /// order; empty while the account's ID is unknown.
    public func assignedSnapshot() -> [TaskItem] {
        guard let me = teamValue.me else { return [] }
        return crossProjectOpenTasks.filter { $0.assigneeID == me }.sortedForList()
    }

    public func projectsSnapshot() -> [Project] {
        projectList.sortedForList()
    }

    public func projectSnapshot(_ id: ProjectID) -> [TaskItem] {
        visibleOpenTasks.filter { $0.projectID == id }.sortedForList()
    }

    /// The project's sections that are not deleted, in list order; none for a project in
    /// the trash.
    public func sectionsSnapshot(_ projectID: ProjectID) -> [ProjectSection] {
        guard deletedProjects[projectID] == nil else { return [] }
        return SectionGrouping.visibleSections(of: projectID, in: sectionList)
    }

    public func groupedProjectSnapshot(_ id: ProjectID) -> [SectionGroup] {
        SectionGrouping.groups(of: id, tasks: projectSnapshot(id), sections: sectionsSnapshot(id))
    }

    public func labelsSnapshot() -> [TaskLabel] {
        labelList.filter { !$0.isDeleted }.sortedForList()
    }

    public func labelTasksSnapshot(_ id: LabelID) -> [TaskItem] {
        guard labelList.contains(where: { $0.id == id && !$0.isDeleted }) else { return [] }
        return crossProjectOpenTasks.filter { $0.labelIDs.contains(id) }.sortedForList()
    }

    public func placesSnapshot() -> [Place] {
        placeList.filter { !$0.isDeleted }.sortedForList()
    }

    /// Every comment of a task, tombstones included, by creation time and ID (issue #159).
    public func commentsSnapshot(of taskID: TaskID) -> [TaskComment] {
        commentRows.values.filter { $0.taskID == taskID }.sorted(by: TaskComment.byCreation)
    }

    public func remindersSnapshot(of taskID: TaskID) -> [Reminder] {
        reminderRows.values.filter { $0.taskID == taskID && !$0.isDeleted }.sortedForList()
    }

    /// Direct children in the parent's project, open and completed, not deleted, in list
    /// order (``Repository/subtasks(of:)``).
    public func subtasksSnapshot(of taskID: TaskID) -> [TaskItem] {
        guard let parent = tasks[taskID], !parent.isDeleted else { return [] }
        return tasks.values.filter { task in
            task.parentID == taskID && task.id != taskID && task.projectID == parent.projectID && !task.isDeleted
        }.sortedForList()
    }

    /// ``Repository/subtaskChecklist(of:)``
    public func subtaskChecklistSnapshot(of taskID: TaskID) -> [SubtaskChecklist.Row] {
        guard let task = visible(taskID) else { return [] }
        guard task.isCompleted || !isListed(task) else {
            return subtasksSnapshot(of: taskID).map { SubtaskChecklist.Row(task: $0) }
        }
        return SubtaskChecklist.rows(below: taskID, among: tasks.values.filter { visible($0.id) != nil })
    }

    public func searchSnapshot(_ text: String) -> [TaskItem] {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let matches = listedTasks.filter { task in
            !task.isDeleted && task.title.range(of: query, options: options) != nil
                || (!task.isDeleted && task.notes?.range(of: query, options: options) != nil)
        }
        let open = matches.filter { !$0.isCompleted }.sortedForList()
        let done = matches.filter(\.isCompleted).sortedForList()
        return open + done
    }

    /// The task, open or completed, unless it is deleted (``Repository/task(_:)``).
    public func taskSnapshot(_ id: TaskID) -> TaskItem? {
        guard let task = tasks[id], !task.isDeleted else { return nil }
        return task
    }

    public func completedTodaySnapshot() -> [TaskItem] {
        let archived = archivedProjectIDs
        return CompletedToday.tasks(
            tasks.values.filter { task in task.projectID.map { !archived.contains($0) } ?? true },
            now: now(), calendar: calendar, dayStartMinutes: dayStartMinutes)
    }

    /// The clock moved back by the day start (``DayStart/accountTime(_:in:)``): an instant
    /// whose calendar day is today.
    private func dayNow() -> Date {
        DayStart(minutes: dayStartMinutes).accountTime(now(), in: calendar)
    }

    /// The first `limit` completed tasks in `scope` (``CompletedList``) and how many there
    /// are (issue #168), never those of a project in the trash.
    public func completedSnapshot(_ scope: CompletedScope, limit: Int = .max) -> CompletedPage {
        // An archived project's completed tasks are on its own screen only (issue #418).
        let archived = scope == .all ? archivedProjectIDs : []
        return CompletedList.page(
            tasks.values.filter { task in
                task.projectID.map { deletedProjects[$0] == nil && !archived.contains($0) } ?? true
            }, in: scope, limit: limit)
    }

    public func commandSyncStateSnapshot(_ id: CommandID) -> CommandSyncState {
        if let outcome = commandOutcomes[id] { return outcome }
        guard let queued = outbox.first(where: { $0.id == id }) else { return .unknown }
        return failedTasks[queued.taskID].map { .failed($0) } ?? .pending
    }

    public func statusSnapshot() -> RepositoryStatus {
        RepositoryStatus(
            isOffline: isOffline,
            pendingChangeCount: outbox.count,
            failedChangeCount: failedTasks.count,
            lastSyncedAt: lastSyncedAt,
            lastError: lastError
        )
    }

    // MARK: - Private

    private var visibleOpenTasks: [TaskItem] {
        listedTasks.filter { !$0.isDeleted && !$0.isCompleted }
    }

    private var archivedProjectIDs: Set<ProjectID> {
        Set(projectList.lazy.filter(\.isArchived).map(\.id))
    }

    /// What every list across projects considers (Today, Upcoming, Planned, Assigned to
    /// me, the label lists): not the tasks of archived projects, which only the project's
    /// own list and Search show (owner decision 2026-12-12, issue #418).
    private var dayListTasks: [TaskItem] {
        let archived = archivedProjectIDs
        guard !archived.isEmpty else { return listedTasks }
        return listedTasks.filter { task in task.projectID.map { !archived.contains($0) } ?? true }
    }

    private var crossProjectOpenTasks: [TaskItem] {
        dayListTasks.filter { !$0.isDeleted && !$0.isCompleted }
    }

    /// Every stored task except the tasks of a project in the trash and the open subtasks that
    /// only their completed parent shows: what the lists, counts and search start from.
    /// Tombstones stay in; each query drops them.
    private var listedTasks: [TaskItem] {
        tasks.values.filter { task in
            isListed(task) && task.projectID.map { deletedProjects[$0] == nil } ?? true
        }
    }

    /// ``KeptSubtasks``
    private func isListed(_ task: TaskItem) -> Bool {
        !KeptSubtasks.contains(task) { visible($0) }
    }

    /// The task unless it is deleted or in a deleted project.
    private func visible(_ id: TaskID) -> TaskItem? {
        guard let task = tasks[id], !task.isDeleted else { return nil }
        return task.projectID.map { deletedProjects[$0] == nil } ?? true ? task : nil
    }

    private func simulateLatency() async throws {
        if latency > .zero {
            try await Task.sleep(for: latency)
        }
    }

    private func checkThrowingFailure() throws {
        switch failure {
        case let .throwing(error):
            throw error
        case let .throwingOnce(error):
            failure = nil
            throw error
        case .storageFailingOnce:
            failure = nil
            throw LocalStoreError.corruptValue("simulated")
        case .failingSync, .rejecting, nil:
            return
        }
    }

    private func applyAndEnqueue(_ command: Command) throws {
        let previous = tasks[command.taskID]
        let updated = try command.apply(to: previous, at: now())
        let reminder = try command.applyToReminder(command.reminderID.flatMap { reminderRows[$0] }, at: now())
        let comment = try command.applyToComment(command.commentID.flatMap { commentRows[$0] }, at: now())
        if case let .rejecting(reason) = failure {
            if command.kind.isReminder || command.kind.isComment {
                // Refused for good: the reminder keeps its previous value (a new one is
                // not kept), and the task shows the refusal.
                rejectedTasks[command.taskID] = reason
                commandOutcomes[command.id] = .rejected(reason: reason)
                if let reminder, let current = previous {
                    recordRefusal(of: command.taskID, reason: reason, server: current, reminder: reminder)
                }
                refreshSyncState(of: command.taskID)
                return
            }
            // Refused for good: the server's value (here: the previous one) wins.
            var serverValue = previous ?? updated
            if previous == nil { serverValue.deletedAt = now() }
            tasks[command.taskID] = serverValue
            rejectedTasks[command.taskID] = reason
            commandOutcomes[command.id] = .rejected(reason: reason)
            // On top of what was refused before, as the outbox keeps every refused op.
            let base = refusedChanges[command.taskID]?.attempted ?? previous
            let attempted = (try? command.apply(to: base, at: now())) ?? updated
            recordRefusal(of: command.taskID, reason: reason, server: serverValue, attempted: attempted)
            refreshSyncState(of: command.taskID)
            return
        }
        rejectedTasks[command.taskID] = nil
        refusedChanges[command.taskID] = nil
        store(updated, for: command.taskID)
        if let reminder { reminderRows[reminder.id] = reminder }
        if let comment { commentRows[comment.id] = comment }
        enqueue(command)
    }

    /// Records a refused task change: `attempted` is what the user wanted, `server` what
    /// the task shows.
    private func recordRefusal(of id: TaskID, reason: String, server: TaskItem, attempted: TaskItem) {
        var change = refusedChanges[id] ?? RejectedChange(
            taskID: id, reason: reason, fields: [], current: server, attempted: server)
        change.reason = reason
        change.current = server
        change.attempted = attempted
        change.fields = TaskField.allCases.filter { $0.value(of: server) != $0.value(of: attempted) }.map(\.rawValue)
        refusedChanges[id] = change
    }

    /// Records a refused reminder change: `reminder` is what the user wanted of it.
    private func recordRefusal(of id: TaskID, reason: String, server: TaskItem, reminder: Reminder) {
        var change = refusedChanges[id] ?? RejectedChange(
            taskID: id, reason: reason, fields: [], current: server, attempted: server)
        change.reason = reason
        let fields = Self.changedFields(from: reminderRows[reminder.id], to: reminder)
        change.attemptedReminders.removeAll { $0.id == reminder.id }
        change.attemptedReminders.append(reminder)
        change.refusedReminderFields[reminder.id] = fields
        change.reminderFields = change.attemptedReminders.flatMap { change.refusedReminderFields[$0.id] ?? [] }
        refusedChanges[id] = change
    }

    /// The wire names of the reminder fields that differ (all that are set for a new one).
    private static func changedFields(from old: Reminder?, to new: Reminder) -> [String] {
        let fields: [(String, Bool)] = [
            ("kind", old?.kind != new.kind),
            ("offset_minutes", old?.offsetMinutes != new.offsetMinutes),
            ("fire_at", old?.fireAt != new.fireAt),
            ("radius_m", old?.radiusMeters != new.radiusMeters),
            ("dismissed_at", old?.dismissedAt != new.dismissedAt),
            ("deleted_at", old?.deletedAt != new.deletedAt),
        ]
        return fields.filter(\.1).map(\.0)
    }

    public func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision] {
        var revisions: [TaskID: CompletionRevision] = [:]
        for id in ids {
            revisions[id] = .edited(timestamp: completionVersions[id, default: 0], device: "fixture")
        }
        return revisions
    }

    private func store(_ task: TaskItem, for id: TaskID) {
        if tasks[id]?.completedAt != task.completedAt { completionVersions[id, default: 0] += 1 }
        tasks[id] = task
    }

    private func enqueue(_ command: Command) {
        outbox.append(command)
        if case let .failingSync(error) = failure {
            failedTasks[command.taskID] = error
            lastError = error
        } else if !isOffline {
            flush()
        }
        refreshSyncState(of: command.taskID)
    }

    /// "Syncs" every pending command whose task has not failed.
    private func flush() {
        let before = outbox.count
        for command in outbox where failedTasks[command.taskID] == nil {
            commandOutcomes[command.id] = .confirmed
        }
        outbox.removeAll { failedTasks[$0.taskID] == nil }
        for id in tasks.keys where failedTasks[id] == nil && rejectedTasks[id] == nil {
            tasks[id]?.syncState = .synced
        }
        if outbox.isEmpty, before > 0 || lastSyncedAt == nil {
            lastSyncedAt = now()
        }
    }

    private func refreshSyncState(of id: TaskID) {
        guard tasks[id] != nil else { return }
        if let error = failedTasks[id] {
            tasks[id]?.syncState = .failed(error)
        } else if let reason = rejectedTasks[id] {
            tasks[id]?.syncState = .rejected(reason: reason)
        } else if outbox.contains(where: { $0.taskID == id }) {
            tasks[id]?.syncState = .notSynced
        } else {
            tasks[id]?.syncState = .synced
        }
    }

    private nonisolated func observe<Element: Sendable>(
        _ makeObserver: @escaping @Sendable (AsyncStream<Element>.Continuation) -> Observer
    ) -> AsyncStream<Element> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Element.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        let token = UUID()
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeObserver(token) }
        }
        Task { await self.addObserver(makeObserver(continuation), token: token) }
        return stream
    }

    private func addObserver(_ observer: Observer, token: UUID) {
        observers[token] = observer
        if !send(to: observer) { observers[token] = nil }
    }

    private func removeObserver(_ token: UUID) {
        observers[token] = nil
    }

    private func notify() {
        reminderCache.invalidate()
        for (token, observer) in observers where !send(to: observer) {
            observers[token] = nil
        }
    }

    /// Sends the current snapshot. Returns `false` once the stream has terminated.
    private func send(to observer: Observer) -> Bool {
        let result: Bool
        switch observer {
        case let .today(c): result = c.yield(todaySnapshot()).isLive
        case let .todayAhead(days, c): result = c.yield(todayAheadSnapshot(days: days)).isLive
        case let .upcoming(c): result = c.yield(upcomingSnapshot()).isLive
        case let .counts(c): result = c.yield(openTaskCountsSnapshot().withoutCompleted).isLive
        case let .completedCounts(c): result = c.yield(completedTaskCountsSnapshot()).isLive
        case let .inbox(c): result = c.yield(inboxSnapshot()).isLive
        case let .planned(c): result = c.yield(plannedSnapshot()).isLive
        case let .projects(c): result = c.yield(projectsSnapshot()).isLive
        case let .trash(c): result = c.yield(trashContents.items(tasks: Array(tasks.values))).isLive
        case let .project(id, c): result = c.yield(projectSnapshot(id)).isLive
        case let .sections(id, c): result = c.yield(sectionsSnapshot(id)).isLive
        case let .groupedProject(id, c): result = c.yield(groupedProjectSnapshot(id)).isLive
        case let .labels(c): result = c.yield(labelsSnapshot()).isLive
        case let .labelTasks(id, c): result = c.yield(labelTasksSnapshot(id)).isLive
        case let .places(c): result = c.yield(placesSnapshot()).isLive
        case let .reminders(id, c): result = c.yield(remindersSnapshot(of: id)).isLive
        case let .comments(id, c): result = c.yield(commentsSnapshot(of: id)).isLive
        case let .subtaskRows(c):
            let children = listedTasks.filter { child in
                guard let id = child.parentID, let parent = tasks[id] else { return false }
                return !child.isDeleted && !parent.isDeleted && child.id != id && child.projectID == parent.projectID
            }
            result = c.yield(children.sortedForList()).isLive
        case let .subtasks(id, c): result = c.yield(subtasksSnapshot(of: id)).isLive
        case let .subtaskChecklist(id, c): result = c.yield(subtaskChecklistSnapshot(of: id)).isLive
        case let .search(text, c): result = c.yield(searchSnapshot(text)).isLive
        case let .status(c): result = c.yield(statusSnapshot()).isLive
        case let .completedToday(c): result = c.yield(completedTodaySnapshot()).isLive
        case let .completed(scope, limit, c): result = c.yield(completedSnapshot(scope, limit: limit)).isLive
        case let .command(id, c): result = c.yield(commandSyncStateSnapshot(id)).isLive
        case let .weekStart(c): result = c.yield(accountWeekStart).isLive
        case let .task(id, c): result = c.yield(taskSnapshot(id)).isLive
        case let .keepsOpenSubtasks(c): result = c.yield(accountKeepsOpenSubtasks).isLive
        case let .groupsTodayByDayPart(c): result = c.yield(accountGroupsTodayByDayPart).isLive
        case let .offersTimeSectors(c): result = c.yield(accountOffersTimeSectors).isLive
        case let .workspaces(c): result = c.yield(workspaceList).isLive
        case let .showsMaps(c): result = c.yield(accountShowsMaps).isLive
        case let .noteAppends(id, c): result = c.yield(appendRows[id] ?? []).isLive
        case let .team(c): result = c.yield(teamValue).isLive
        case let .ownAvatarVersion(c):
            let version = teamValue.me.map { me in
                avatarPictures[me]?.version ?? teamValue.avatarVersion(of: me) ?? 0
            }
            result = c.yield(version).isLive
        case let .assigned(c): result = c.yield(assignedSnapshot()).isLive
        case let .showsOthersTasks(c): result = c.yield(accountShowsOthersTasks).isLive
        case let .appLinks(c): result = c.yield(accountAppLinks).isLive
        case let .dayOrder(c): result = c.yield(accountDayOrder).isLive
        case let .purgedUnsentChanges(c): result = c.yield(purgedUnsentCount).isLive
        case let .restoreAccessNotice(c): result = c.yield(restoreAccess).isLive
        case let .undoReach(c): result = c.yield(()).isLive
        case let .stoppedMoveNotice(c): result = c.yield(stoppedMove).isLive
        case let .refusedStructureChanges(c): result = c.yield(refusedStructure).isLive
        }
        return result
    }
}

extension AsyncStream.Continuation.YieldResult {
    fileprivate var isLive: Bool {
        if case .terminated = self { return false }
        return true
    }
}
