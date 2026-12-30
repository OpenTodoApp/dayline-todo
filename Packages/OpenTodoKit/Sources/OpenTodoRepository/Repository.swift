import Foundation
import OpenTodoAPI
import OpenTodoModel

/// An opaque identity for a task's completion field. An open task can have a newer
/// identity than another open snapshot of the same task after a completion and reopen.
public struct CompletionRevision: Hashable, Codable, Sendable {
    private let timestamp: Int64?
    private let device: String?

    static let initial = Self(timestamp: nil, device: nil)
    static func edited(timestamp: Int64, device: String) -> Self {
        Self(timestamp: timestamp, device: device)
    }
}

struct CompletionSuperseded: Error {}

/// The only data API the UI layer uses (docs/architecture.md, "Data flow").
///
/// - **Reads** are observable queries. Each returns an `AsyncStream` that yields the
///   current snapshot right away and a new snapshot after every change. Cancel the
///   iterating task to stop observing. Reads never wait on the network.
/// - **Writes** are ``Command``s. `perform` applies the command locally, queues it
///   for sync and returns without waiting for the server. Performing a command whose
///   ID was already performed does nothing and returns the same ID, so duplicate
///   deliveries (for example from the Watch) are harmless.
/// - **Undo** applies the command's inverse. If the original has not been sent yet,
///   its pending operation is cancelled instead of sending both.
///
/// **Open subtasks of a completed parent** (issue #136): as in OpenTodo only the detail of a
/// completed task above them has them (``subtaskChecklist(of:)``), whatever project they are in.
/// They are in no list, count or search, and their reminders wait, until no task above them is
/// completed. ``keepsOpenSubtasks()`` does not matter here: it
/// only decides what completing a parent does (docs/server-contract.md, "Nesting and sections").
///
/// Implementations: `FixtureRepository` (prototype, previews, tests) and
/// `LiveRepository` (WP-23).
public protocol Repository: Sendable {
    /// All subtask rows, including completed children for progress, in list order.
    func subtaskRows() -> AsyncStream<[TaskItem]>
    /// Open tasks due today, with an Overdue section (see ``TodayBucketing``).
    func today() -> AsyncStream<TodayBuckets>
    /// The tasks of ``today()`` and those that join it over the next `days` days, for the
    /// Watch and the widgets, which keep showing Today while the app does not run.
    /// Re-evaluated after every change and, like ``today()``, when the day changes.
    func todayAhead(days: Int) -> AsyncStream<TodayAhead>
    /// Screen rows may defer notes and location until ``task(_:)`` loads the full task.
    func todayRows() -> AsyncStream<TodayBuckets>
    func upcomingRows() -> AsyncStream<[UpcomingDay]>
    func inboxRows() -> AsyncStream<[TaskItem]>
    func plannedRows() -> AsyncStream<[TaskItem]>
    func assignedRows() -> AsyncStream<[TaskItem]>
    func labelRows(_ id: LabelID) -> AsyncStream<[TaskItem]>
    func projectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]>
    func groupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]>
    func searchRows(_ text: String) -> AsyncStream<[TaskItem]>
    /// Counts for live sidebar subscribers, like ``openTaskCounts()``.
    func sidebarCounts() -> AsyncStream<OpenTaskCounts>
    /// The completed tasks of each visible project, the history behind the progress rings
    /// (``OpenTaskCounts/completedProjects``). A stream of its own, so the badges never
    /// wait for it. The default implementation yields nothing: not known.
    func completedTaskCounts() -> AsyncStream<[ProjectID: Int]>
    /// Open tasks due after today, grouped by calendar day in the user's zone, earliest
    /// day first (see ``UpcomingGrouping``). Re-evaluated after every change and, like
    /// ``today()``, when the day changes.
    func upcoming() -> AsyncStream<[UpcomingDay]>
    /// Open-task counts of the Inbox, Today (overdue included) and each project, for
    /// badges and the project list (see ``OpenTaskCounts``). Re-evaluated after every
    /// change and, like ``today()``, when the day changes. Without the completed tasks
    /// (``completedTaskCounts()``).
    func openTaskCounts() -> AsyncStream<OpenTaskCounts>
    /// Open Inbox tasks (no project and no plan, see ``TaskItem/isInInbox``), in
    /// list order.
    func inbox() -> AsyncStream<[TaskItem]>
    /// Open tasks planned by a time sector and no due date (``SectorPlan/isPlanned(_:)``),
    /// with or without a project, in list order (issue #188): Upcoming's planned part,
    /// which groups them relative to today and the account's ``weekStart()``
    /// (``SectorPlan/groups(for:today:firstWeekday:)``). The grouping is left to the
    /// caller because it depends on the day and the week start, not on the stored rows.
    /// Listed whether or not ``offersTimeSectors()`` is on ("Off hides the controls, never
    /// a sector", upstream docs/time-sectors.md v1.15.0).
    func planned() -> AsyncStream<[TaskItem]>
    /// All projects, in list order.
    func projects() -> AsyncStream<[Project]>
    /// ``projects()`` with what a server restore had kept aside when they were read, for a window that
    /// offers them as places for a task (issue #81). Also yields when only that changed. The default
    /// implementation knows of no restore.
    func listedProjects() -> AsyncStream<ListedProjects>
    /// The account's retained task and project tombstones, newest first.
    func trash() -> AsyncStream<[TrashItem]>
    /// Restore a retained item through the sync outbox.
    func restore(_ item: TrashItem.ID) async throws
    /// Open tasks of one project, in list order. Empty for an unknown or empty project.
    func project(_ id: ProjectID) -> AsyncStream<[TaskItem]>
    /// The sections of one project (not deleted), in list order `(position, id)`. Empty
    /// for a project without sections and for a deleted project (its sections are
    /// orphans and hidden).
    func sections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]>
    /// The open tasks of ``project(_:)`` under their section headings (see
    /// ``SectionGrouping``): "No section" first (only when it has tasks; it also holds
    /// tasks whose section is unknown, deleted or in another project), then every section
    /// of ``sections(_:)`` in list order, empty ones included. Tasks in list order.
    func groupedProject(_ id: ProjectID) -> AsyncStream<[SectionGroup]>
    /// All labels that are not deleted, in list order `(position, id)`. Resolve a task's
    /// ``TaskItem/labelIDs`` with ``LabelLookup``, which hides unknown and deleted IDs.
    func labels() -> AsyncStream<[TaskLabel]>
    /// Open tasks carrying the label, in list order. Empty for an unknown or deleted label.
    func labelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]>
    /// How many tasks ``labelRows(_:)`` lists for each label of ``labels()``, after every change. A
    /// label is missing until its count is known, and `0` without open tasks. The default
    /// implementation observes one list per label.
    func labelCounts() -> AsyncStream<[LabelID: Int]>
    /// The saved locations that are not deleted, in list order `(position, id)` (WP-45).
    /// Read-only here: the official apps create and edit them ("saved locations are written
    /// through sync", upstream docs/api.md v1.15.0). Encrypted ones are included
    /// (``Place/isEncrypted``) and shown as encrypted. Link a task to one with
    /// ``Command/setLocation(_:toPlace:id:)``; show a task's location with
    /// ``TaskLocation/resolved(with:)``.
    func places() -> AsyncStream<[Place]>
    /// The reminders of a task that are not deleted, every kind, by creation time and ID
    /// (WP-45). Empty for an unknown task. This client changes only location reminders
    /// (``Command/addLocationReminder(to:kind:radiusMeters:reminderID:at:id:)`` and the
    /// builders next to it).
    func reminders(of taskID: TaskID) -> AsyncStream<[Reminder]>
    /// A sparse account-wide snapshot for scheduling time and location reminders.
    func reminderSnapshot() async throws -> ReminderSnapshot
    /// The local store's committed revision, independent of sync activity.
    var reminderRevision: UInt64 { get }
    func reminderChanges() -> AsyncStream<Void>
    /// Signals every later change of a section of any project (created, renamed, moved, deleted),
    /// for who shows several projects in the order of their sections: ``reminderChanges()``
    /// leaves these out. Sends nothing at first. The default implementation ends at once;
    /// ``FixtureRepository`` signals its sections with ``reminderChanges()``.
    func sectionChanges() -> AsyncStream<Void>
    /// Every comment of a task, deleted ones included (a thread shows a placeholder in
    /// their place), by creation time and ID (issue #159; upstream docs/sync.md v1.15.0,
    /// "Comments"). Order them into threads with ``CommentThreads/order(_:)``. Empty for an
    /// unknown task. Written with ``Command/addComment(to:text:authorID:at:commentID:id:)``
    /// and ``Command/deleteComment(_:id:)``. The default implementation yields an empty
    /// list once, for a repository without comments.
    func comments(of taskID: TaskID) -> AsyncStream<[TaskComment]>
    /// Whether the user has maps on: the synced `user_prefs.maps` is anything but `"off"`
    /// (upstream web/src/lib/locations.ts v1.15.0, `mapsPrefOn`: "anything but "off" reads
    /// as on"; openspec/specs/task-locations/spec.md: "after sync none of their devices
    /// shows a map or offers address search"). While it is `false`, the Where editor offers
    /// no address search (``searchPlaces(_:language:)``); typed names, coordinates and saved
    /// locations keep working. Yields the current value right away and again whenever it
    /// changes, without repeats. Read-only: the switch is in the web app's Settings ›
    /// General. The default implementation yields `true` once.
    func showsMaps() -> AsyncStream<Bool>
    /// Searches places through the server's map proxy (`GET /api/v1/maps/search`, issue
    /// #93): what the user typed goes to the signed-in OpenTodo server, which asks its map
    /// provider; nothing goes to Apple, and the device's position is never sent. Needs a
    /// connection. The default implementation throws ``PlaceSearchError/unavailable``.
    /// - Parameters:
    ///   - query: The text typed in the Where editor.
    ///   - language: The interface language for the results, such as `en` or `de`.
    /// - Returns: At most five results, in the server's order.
    /// - Throws: ``PlaceSearchError``.
    func searchPlaces(_ query: String, language: String) async throws(PlaceSearchError) -> [PlaceSearchResult]
    /// Whether this repository has a server to ask for Quick Add, even if it is currently offline.
    var supportsServerQuickAddParsing: Bool { get }
    /// How the server reads a Quick Add line (`POST /api/v1/quick-add/parse`, issue #313):
    /// the line goes to the signed-in OpenTodo server, which reads it with the account's
    /// languages, projects and week start and writes nothing. `today` and `now` are the
    /// device's date and wall time. At most 60 requests a minute per account are sent; above
    /// that, and for a while after the server answered `429`, nothing is sent and
    /// ``OpenTodoModel/AppError/rateLimited(retryAfter:)`` is thrown. The default implementation
    /// returns `nil` for repositories without a server.
    /// - Throws: ``OpenTodoModel/AppError``, ``OpenTodoAPI/OpenTodoRefusal``, `CancellationError`.
    func parseQuickAdd(_ line: String, today: CalendarDay, now: WallTime) async throws -> QuickAddParseAnswer?
    /// The direct subtasks of a task (`parent_id`, server-contract.md "Trees"), open and
    /// completed, never deleted, in list order `(position, id)` (issue #125). Unlike the
    /// lists, it also holds subtasks that are completed, parked in Someday or deferred.
    /// Only children in the parent's project count. Empty for an unknown or deleted task; a
    /// task is never its own subtask. Walk it again for deeper levels (see ``subtree(of:)``):
    /// that is what completing, moving or deleting the parent takes along.
    func subtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]>
    /// What the task's detail lists under Subtasks (``SubtaskChecklist``): the same, or of a
    /// completed task everything below it, in other projects too (issue #136). Only to show it.
    func subtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]>
    /// One task, open or completed, as stored now: what the task detail shows (issue
    /// #136). `nil` while the task is unknown, deleted or in a deleted project. Unlike the
    /// lists, it finds every task however it is planned: parked in Someday without a
    /// project, deferred or completed.
    func task(_ id: TaskID) -> AsyncStream<TaskItem?>
    /// The task's read-only origin, observed only by its detail.
    func taskOrigin(_ id: TaskID) -> AsyncStream<TaskOrigin>

    // The same reads once, for what decides a write or answers one question. They throw
    // when the local copy cannot be read, where the streams wait until it can. The default
    // implementations take the first value of the stream.

    /// The first value of ``task(_:)``.
    func currentTask(_ id: TaskID) async throws -> TaskItem?
    /// The first value of ``subtasks(of:)``.
    func currentSubtasks(of taskID: TaskID) async throws -> [TaskItem]
    /// The first value of ``projects()``.
    func currentProjects() async throws -> [Project]
    /// The first value of ``sections(_:)``.
    func currentSections(_ projectID: ProjectID) async throws -> [ProjectSection]
    /// Whether the account keeps open subtasks when their parent is completed: the synced
    /// `user_prefs.complete_subtasks` is `"keep"` (upstream openspec/specs/subtasks/spec.md
    /// v1.15.0, "Completing a parent"; REST `/api/v1/me` `keep_open_subtasks`). `false`, the
    /// default, completes a parent's open subtasks with it; an account without the setting,
    /// one not synced yet and any other value read as `false`. Yields the current value
    /// right away and again whenever it changes, without repeats: a change made on this
    /// device (``setKeepsOpenSubtasks(_:)``) at once, also offline, and one made on another
    /// device once sync has pulled it.
    func keepsOpenSubtasks() -> AsyncStream<Bool>
    /// Changes the account's choice (issue #148): Settings' "Complete subtasks with parent"
    /// switch, on (`keeps` `false`) by default. Writes `user_prefs.complete_subtasks` as one
    /// ordinary op, `"keep"` or `""`, as the web app does ("an ordinary op, so it works
    /// offline and syncs", upstream web/src/lib/userPrefs.ts v1.15.0). Applies at once on
    /// this device, offline too, and reaches the account's other devices through sync,
    /// last writer wins. Not undoable: the switch is set back the same way.
    /// - Throws: ``AppError`` when the change cannot be stored locally.
    func setKeepsOpenSubtasks(_ keeps: Bool) async throws
    /// Whether the account groups Today by part of the day: the synced
    /// `user_prefs.day_parts` is `"on"` (WP-27c). "Day parts are off until you turn on
    /// **Group by day part** … The choice is yours alone and reaches your other devices"
    /// (upstream docs/day-parts.md v1.15.0); "an empty or unknown value SHALL read as off"
    /// (openspec/specs/day-parts/spec.md v1.15.0, "Day parts preference"); `"on"` is the
    /// value the web app writes (web/src/lib/dayParts.ts v1.15.0). `false`, the default,
    /// also for an account not synced yet. While it is `true`, show Today's day as
    /// ``TodayBuckets/groupedByDayPart(calendar:)``, Today in
    /// ``TodayBuckets/orderedByDayPart(calendar:)`` and each Upcoming day in
    /// ``UpcomingDay/orderedByDayPart(calendar:)`` (the due order by part of the day,
    /// ``DayPartOrder``, issue #166), and offer Morning and Afternoon
    /// (``Command/setPartOfDay(_:to:id:)``); while it is `false`, exactly as ``today()``
    /// and ``upcoming()``, and only This Evening. Yields the current value right away and
    /// again whenever it changes, without repeats. Read-only: the setting is changed in the
    /// web app.
    func groupsTodayByDayPart() -> AsyncStream<Bool>
    /// Whether the account offers time sectors: the synced `user_prefs.time_sectors` is
    /// `"on"` (issue #166). "Empty or any unknown value means off, `on` means on" (upstream
    /// openspec/specs/time-sectors/spec.md v1.15.0, "Time sectors switch"). While it is
    /// off, "the Sector segment is hidden unless the task has a sector … Chips, filters,
    /// placement and every API SHALL keep working": the switch hides only the controls that
    /// set a sector (``Command/setSector(_:to:id:)``), never a sector a task has, and
    /// changes no list. `false`, the default, also for an account not synced yet. Yields
    /// the current value right away and again whenever it changes, without repeats.
    /// Read-only: the setting is changed in the web app.
    func offersTimeSectors() -> AsyncStream<Bool>
    /// The account's day order (issue #390): the synced `user_prefs.today_sort_by`,
    /// `today_sort_dir` and `today_manual_order`, which Today and Upcoming share upstream
    /// ("Today and Upcoming share one **Manual order**", upstream
    /// docs/arrange-built-in-views.md v1.15.0), with Upcoming's own `upcoming_sort_by` and
    /// `upcoming_sort_dir` (``DayOrderSettings/page(_:)``). While
    /// ``DayOrderSettings/isManual``, Today lists the day's tasks in that order
    /// (``DayOrder/arranged(_:order:)``; Overdue keeps its own), and Upcoming each of its
    /// days while its own sort says so. Yields the current value right away and again whenever it changes,
    /// without repeats; a move made here (``StructureIntent/placeInDayOrder(_:_:shown:page:pins:)``)
    /// counts at once, offline too. The default implementation yields
    /// ``DayOrderSettings/none`` once.
    func dayOrder() -> AsyncStream<DayOrderSettings>
    /// The account's workspaces as the last sync exchange listed them (issue #196),
    /// unsorted; empty before the first exchange that lists them and for a server without
    /// workspaces. Yields the current list right away and again whenever it changes,
    /// without repeats. Read-only: workspaces are created and changed in the web app. What
    /// belongs to which workspace is on the rows (``Project/workspaceID``,
    /// ``TaskLabel/workspaceID``, ``TaskItem/workspaceID``); ``WorkspaceScope`` partitions
    /// the lists with it. The lists themselves are never filtered here. The default
    /// implementation yields an empty list.
    func workspaces() -> AsyncStream<[Workspace]>
    /// The account's team data (issue #159): its own account ID and the shared projects it
    /// belongs to with the user's role, the owner and the members (``Team``), as the last
    /// sync exchange listed them. ``Team/none`` before the first exchange that lists them
    /// and for a repository without them. Yields the current value right away and again
    /// whenever it changes, without repeats. Read-only: sharing and roles change in the web
    /// app. Member e-mail addresses are never part of it. The default implementation yields
    /// ``Team/none``.
    func team() -> AsyncStream<Team>
    /// The profile picture of the account `user` (issue #397): the signed-in account's own
    /// or that of someone it shares a project with, as the bytes of a JPEG or PNG that
    /// passed ``AvatarImageCheck``; `nil` when there is none to show, and then the app shows
    /// the initials: no picture, not loaded yet and offline, or any failure. Never throws.
    ///
    /// `version` is the picture's version as the memberships list it
    /// (``Team/avatarVersion(of:)``) or, for the account itself, as ``ownAvatarVersion()``
    /// gives it. A picture is loaded once per version and then read from the account's
    /// cache; `0` means no picture; `nil` (not known yet) answers with what is cached and
    /// asks nothing. The default implementation answers `nil`.
    func avatar(of user: UserID, version: Int?) async -> Data?
    /// The version of the signed-in account's own profile picture (issue #397): `0` for no
    /// picture, `nil` while it is not known (offline before the first answer, a repository
    /// without a server). The current value right away and again when it changes, without
    /// repeats. The default implementation yields `nil` once.
    func ownAvatarVersion() -> AsyncStream<Int?>
    /// The version of the account's own profile picture, asked from the server now where
    /// only the server knows it (issue #397): for Settings, where the user looks at their
    /// account; elsewhere ``ownAvatarVersion()`` asks rarely. `nil` when it is not known.
    /// The default implementation answers `nil`.
    func refreshedOwnAvatarVersion() async -> Int?
    /// The task that took `id`'s place in a change made on this device during this launch
    /// (issue #334): the copy after a move into or out of a shared project, or the
    /// original again after that move was undone. `nil` otherwise. The task detail follows
    /// it instead of showing the task as gone. The default implementation returns `nil`.
    func replacement(of id: TaskID) async -> TaskID?
    /// What is kept aside on this device under `id` with a project of the account's own, because
    /// a restored server doesn't confirm that it still is (issue #81): one key for each time.
    /// Empty for none. The task is then not shown, and ``task(_:)`` either finds none or another
    /// project's task with the same ID. The key goes when the project comes back.
    ///
    /// Also a key of the owner, for a task of somebody else's project that a restore gave another one.
    /// Nothing is kept aside for it, and it stays for good (``OpenedTask/isBesideWithheld``). Throws
    /// when it can't be told. The default implementation returns none.
    func withheldKeys(of id: TaskID) async throws -> Set<String>
    /// The task under `id` for a screen that opens it (``OpenedTask``, issue #81). Throws when it
    /// can't be told whose it is.
    func openedTask(_ id: TaskID) async throws -> OpenedTask
    /// ``perform(_:)`` for a change made on the screen that has `opened` open: of that task, of its
    /// subtasks, comments and reminders. Decided in the transaction that writes (issue #81).
    /// - Returns: The command's ID, or `nil` when the ID stands for another task by now, or the
    ///   change would go into another project than the user chose. Nothing was written then.
    /// - Throws: Also ``CommandError/taskNotFound(_:)`` for a new subtask whose parent is gone.
    func perform(_ command: Command, on opened: OpenedTask) async throws -> CommandID?
    /// The same for ``actOnOccurrence(_:)``. After `nil` nothing was sent.
    func actOnOccurrence(_ action: OccurrenceAction, on opened: OpenedTask) async throws -> CommandID?
    /// The same for ``discardRejectedChanges(of:)``: `false` when nothing was discarded.
    func discardRejectedChanges(on opened: OpenedTask) async throws -> Bool
    /// The same for ``appendToNote(_:text:appendID:)``, which then throws
    /// ``NoteAppendError/notFound``.
    func appendToNote(on opened: OpenedTask, text: String, appendID: String) async throws
    /// Yields right away, and again whenever ``undosOutOfReach(among:)`` and
    /// ``isKeptAway(tasks:projects:since:)`` may answer differently: a server restore keeps something
    /// aside or lets it back in, an access ended, or a project has another owner since a restore
    /// (issue #81). Dismissing
    /// ``restoreAccessNotice()`` changes nothing here. The default implementation never yields.
    func undoReachChanges() -> AsyncStream<Void>
    /// Those of `steps`, IDs for ``undo(_:)``, that are refused now because they are about
    /// something this account can't reach any more, that a restore keeps aside, or that was in a
    /// project which another owner has since a restore (issue #81).
    /// Nothing may name them then. A step made since in another project with the same ID is not
    /// one of them. Throws when it can't be told. The default implementation returns none.
    func undosOutOfReach(among steps: Set<CommandID>) async throws -> Set<CommandID>
    /// Whether a restore keeps one of these tasks or projects out of the account (issue #81),
    /// also when another one has its ID now, or another owner has it since `mark`: for a change made
    /// at `mark` that was never stored and must not be made any more. Throws when it can't be told.
    /// The default implementation returns `false`.
    func isKeptAway(tasks: Set<TaskID>, projects: Set<ProjectID>, since mark: RestoreMark) async throws -> Bool
    /// ``perform(_:)`` for a change that was never stored and is tried again (Retry). What
    /// ``isKeptAway(tasks:projects:since:)`` answers is decided once more in the transaction that
    /// writes: a sync can apply a restore after that answer (issue #81). The default
    /// implementation performs it.
    /// - Parameters:
    ///   - mark: of the time when the user made the change, or of an earlier one.
    ///   - opened: For a change made on the screen that had this task open, with its own mark as
    ///     `mark`: the ID has to stand for it still, as for ``perform(_:on:)``.
    /// - Returns: The command's ID, or `nil` when a restore keeps aside what `command` is about,
    ///   also when another task or project has its ID now, or another owner has it since `mark`.
    ///   Nothing was written then.
    func performUnlessKeptAway(
        _ command: Command, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID?
    /// The same for ``actOnOccurrence(_:)``. After `nil` nothing was sent.
    func actOnOccurrenceUnlessKeptAway(
        _ action: OccurrenceAction, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID?
    /// What a server restore keeps aside now, and which projects have another owner since one (issue
    /// #81), for a form to remember with the project its user chooses, and for a change that failed.
    /// ``undoReachChanges()`` says when it may be another one. The default implementation returns one
    /// of an unknown time.
    func restoreMark() async throws -> RestoreMark
    /// Creates `task` like ``perform(_:)``, in the project the user chose at `mark`. A restore can
    /// have kept that project aside or taken it away since then, and another owner's can have its ID;
    /// this is decided in the transaction that writes (issue #81). The default implementation
    /// performs it.
    /// - Parameter isKnown: Whether this device has had the project since it was chosen. When it is
    ///   missing in that transaction, it is gone: the access to it ended, or it was deleted for good.
    ///   Any other missing project can be one that is not synced yet, and takes the task.
    /// - Throws: ``CommandError/unsupported(_:_:)`` with `readOnlyProject` for a project that is kept
    ///   aside, gone or another owner's since. Nothing was written then.
    func create(
        _ task: TaskItem, id: CommandID, chosenAt mark: RestoreMark, isKnown: Bool
    ) async throws -> CommandID
    /// ``perform(_:)`` for a move into the project that the user chose at `mark`, from a list or by drag
    /// and drop. Another owner's project can have its ID since then, and would get the task; this is
    /// decided in the transaction that writes (issue #81). Any other change is just performed. The
    /// default implementation performs every one.
    /// - Returns: The command's ID, or `nil` when the ID stands for another project by now. Nothing was
    ///   written then.
    func perform(_ command: Command, chosenAt mark: RestoreMark) async throws -> CommandID?
    /// The tasks that have the ID of an earlier one since a restore (``TaskNamesake``, issue #81), by ID:
    /// what the Watch, the widgets and notifications need to say later which of the two a change
    /// is about. Yields right away and again after every change. The default implementation
    /// yields none, once.
    func namesakes() -> AsyncStream<[TaskID: TaskNamesake]>
    /// Whether the ID of `shown` now stands for another task than its row did: a restore came
    /// between. Throws when it can't be told. The default implementation returns `false`.
    func isAnother(_ shown: ShownTask) async throws -> Bool
    /// Performs a completion or reopening made outside the app on the row `shown`: on the Watch, in
    /// a widget or on a notification. It can have waited while the server was restored, so
    /// ``isAnother(_:)`` is decided in the transaction that writes, also for the task of `command`
    /// when that is another one that changes along, such as a subtask (issue #81).
    /// - Parameter revision: as for ``performCompletion(_:ifUnchangedSince:)``; `nil` for any.
    /// - Returns: `false` when the task was completed or reopened since `revision`.
    /// - Throws: ``CommandError/taskNotFound(_:)`` when the row showed another task: the one it
    ///   showed is not in the account any more. What ``perform(_:)`` throws, too.
    func perform(
        _ command: Command, for shown: ShownTask, ifUnchangedSince revision: CompletionRevision?
    ) async throws -> Bool
    /// Open tasks assigned to the signed-in account (``TaskItem/assigneeID``, ``Team/me``),
    /// across projects, with or without a project, however they are planned (deferred and
    /// Someday ones included), in list order; never completed or deleted ones, tasks of a
    /// deleted project (issue #159, "Assigned to me": "every open task
    /// assigned to you, across projects", upstream docs/roles-and-assignments.md v1.15.0).
    /// Empty while the account's own ID is unknown. The default implementation yields an
    /// empty list.
    func assignedToMe() -> AsyncStream<[TaskItem]>
    /// Whether Today and Upcoming also list the tasks assigned to others (issue #159, "Show
    /// tasks assigned to others"): the account's synced `user_prefs.today_assignees` is
    /// `"all"`. "`all` turns it on; empty, `mine` and any other value read as off and SHALL
    /// not be rewritten" (upstream openspec/specs/task-assignment/spec.md v1.15.0, "Personal
    /// views hide tasks assigned to others"). Yields the current value right away and again
    /// whenever it changes, without repeats: a change made on this device
    /// (``setShowsOthersTasks(_:)``) at once, also offline, and one made on another device
    /// once sync has pulled it. The default implementation yields `false` once.
    func showsOthersTasks() -> AsyncStream<Bool>
    /// Turns "Show tasks assigned to others" on or off for the account (owner decision,
    /// 2026-12-10: follow the server). Writes `user_prefs.today_assignees` as one ordinary
    /// op, `"all"` or `"mine"`, as the web app does (`setOthersTasksShown`, upstream
    /// web/src/lib/userPrefs.ts v1.15.0): it applies at once on this device, offline too,
    /// and reaches the account's other devices through sync, last writer wins. Not
    /// undoable: the switch is set back the same way. The default implementation does
    /// nothing (a repository without the account's settings).
    /// - Throws: ``AppError`` when the change cannot be stored locally.
    func setShowsOthersTasks(_ shows: Bool) async throws
    /// Which links to other apps may open (issue #120, docs/app-links.md): the account's
    /// synced `user_prefs.app_link_schemes`, empty until the person allows an app, with this
    /// device's choices about asking first. Yields the current value right away and again
    /// whenever it changes, without repeats. Anything that cannot be read allows nothing.
    /// The default implementation yields ``AppLinkSettings/none`` once.
    func appLinks() -> AsyncStream<AppLinkSettings>
    /// The same once, as it is now. Decides whether a link opens, so that a change that has
    /// not reached the screen yet counts already.
    func currentAppLinks() async throws -> AppLinkSettings
    /// Changes the list or this device's choices about it. The list syncs like
    /// ``setShowsOthersTasks(_:)``; the choices stay on this device. The default
    /// implementation does nothing (a repository without the account's settings).
    /// - Throws: ``StructureError/notAllowed`` when the account's list cannot be changed here
    ///   (``AppLinkSettings/isEditable``), ``AppLinkEntryProblem/full`` for one entry too
    ///   many, ``AppError`` when the change cannot be stored locally.
    func changeAppLinks(_ change: AppLinkChange) async throws
    /// Tasks (open and completed, never deleted) whose title or notes contain `text`,
    /// ignoring case and diacritics. Open tasks first. Empty for blank `text`.
    /// The server has no search endpoint; search always runs over the local copy
    /// (server-contract.md, "Search fields").
    func search(_ text: String) -> AsyncStream<[TaskItem]>
    /// Sync status for "Last synced 14:02", the pending-changes count and error banners.
    func status() -> AsyncStream<RepositoryStatus>
    /// Whether the lists show everything the local copy holds, now and after every change.
    /// The default implementation yields ``LocalDataHealth/healthy`` once.
    func localDataHealth() -> AsyncStream<LocalDataHealth>
    /// Reads again now what ``LocalDataHealth/isReadFailing`` is about. Without it the
    /// repository tries again by itself, with growing pauses.
    func retryLocalReads()
    /// Tasks completed since the start of the account's day (the repository's calendar
    /// and time zone, with the day starting at the account's day start like ``today()``),
    /// most recently completed first, never deleted ones and never those of a deleted
    /// project (see ``CompletedToday``). Re-evaluated after every change and, like
    /// ``today()``, when the day changes. The Watch snapshot uses it, so completions made
    /// on the iPhone or the Mac stay visible there (issue #75).
    func completedToday() -> AsyncStream<[TaskItem]>
    /// The completed tasks in `scope` that the local copy holds, most recently completed
    /// first, never deleted ones and never those of a deleted project (see
    /// ``CompletedList``), for the Completed list and a project's "Show completed"
    /// (issue #89): the first `limit` of them and how many there are in all
    /// (``CompletedPage``, issue #168), so a long history is not decoded on every change.
    /// Ask again with a higher `limit` for more ("Show More"; ``CompletedList/pageSize``).
    /// Re-evaluated after every change; it does not depend on the day.
    func completed(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage>
    /// How far one performed command got: pending, sent, confirmed by the server, failed
    /// or rejected (see ``CommandSyncState`` for how the states of its ops combine).
    /// Yields the current state right away and again whenever it changes. Unlike a task's
    /// ``SyncState``, ``CommandSyncState/confirmed`` means the server acknowledged every
    /// op of this very command (issue #75).
    func commandSyncState(_ id: CommandID) -> AsyncStream<CommandSyncState>
    /// The current ``commandSyncState(_:)``, once.
    func commandSyncStateSnapshot(_ id: CommandID) async throws -> CommandSyncState
    /// The account's first day of the week, `user_prefs.week_start` (see ``WeekStart``),
    /// for the When picker's Next Week (issue #121). ``WeekStart/system`` (the device
    /// calendar's) while the account has none or it has not been synced; unknown values
    /// read as ``WeekStart/system`` too. Yields the current value right away and again
    /// whenever it changes, without repeats. Read-only: the setting is changed in the web
    /// app and arrives through sync.
    func weekStart() -> AsyncStream<WeekStart>
    /// The account's day start (`user_prefs.day_start`) in minutes after midnight
    /// (0…360), as the lists last read it: ``today()``, ``upcoming()``,
    /// ``openTaskCounts()`` and ``completedToday()`` count a time before it as the previous
    /// day. The When picker and Quick Add plan Today and Tomorrow with it (issue #139). 0
    /// (midnight) until a value has been synced; read-only like ``weekStart()``. The
    /// default implementation is 0.
    var dayStartMinutes: Int { get }
    /// Yields when "today" may have moved although no task changed: at the account's day
    /// start, after a time-zone change, and after a sync run that changed
    /// ``dayStartMinutes`` or found that the day has changed. The lists re-run their queries
    /// then, but send nothing when their rows stay the same, so whatever names today without
    /// depending on the rows (Upcoming's today and week strip, the Completed headings)
    /// re-reads it on this signal. Each call returns a new stream; cancel the iterating
    /// task to stop. The default implementation never yields.
    func dayChanges() -> AsyncStream<Void>

    /// Applies `command` locally and queues it for sync.
    /// - Returns: the command's ID, for ``undo(_:)``.
    /// - Throws: ``AppError`` when the change cannot even be stored locally, or
    ///   ``CommandError`` when the command does not fit the current state.
    ///   Network failures after the local write do not throw; they mark the task
    ///   ``SyncState/failed(_:)`` instead, and the input is kept. An operation the
    ///   server refuses for good marks it ``SyncState/rejected(reason:)``.
    @discardableResult
    func perform(_ command: Command) async throws -> CommandID

    /// Opaque versions of the completion field, including pending local edits. Used only
    /// when a group of completions can outlive the process that planned it.
    func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision]

    /// Returns false when a newer edit superseded the planned completion.
    func performCompletion(_ command: Command, ifUnchangedSince revision: CompletionRevision) async throws -> Bool

    /// Undoes a performed command by applying its inverse.
    /// - Returns: the ID of the inverse command. Undoing that ID redoes the original.
    /// - Throws: ``CommandError/unknownCommand(_:)``, ``CommandError/alreadyUndone(_:)``,
    ///   or the errors of ``perform(_:)``.
    @discardableResult
    func undo(_ commandID: CommandID) async throws -> CommandID

    /// Completes or skips the current occurrence of a repeating series through the
    /// server, which plans the next date (issue #221). Unlike ``perform(_:)`` it needs a
    /// connection and writes nothing locally until the server's result is pulled.
    /// ``perform(_:)`` sends a `complete` of an open series this way too. The default
    /// refuses with ``UnsupportedWrite/recurringCompletion``.
    /// - Returns: the action's ID, for ``undo(_:)``.
    /// - Throws: ``AppError`` (offline, …), `OpenTodoRefusal` (the server refused: the
    ///   date is no longer the current occurrence, …), or ``CommandError``.
    @discardableResult
    func actOnOccurrence(_ action: OccurrenceAction) async throws -> CommandID

    /// Retries every change marked ``SyncState/failed(_:)`` (the "Retry" action).
    func retryFailed() async

    /// Applies a change to projects, sections or labels locally and queues it for sync
    /// (issue #320): the ops the OpenTodo web app writes for it (``StructurePlanner``), in
    /// one batch, offline too. ``undo(_:)`` with the returned ID writes the previous values
    /// back. Performing an ID again does nothing. The default refuses with
    /// ``StructureError/notAllowed``.
    /// - Throws: ``StructureError`` when the change does not fit the stored rows or the
    ///   user's role, or would replace a name stored end-to-end encrypted
    ///   (``StructureError/notAllowed``, issue #32; undo and redo too), ``AppError`` when it
    ///   cannot be stored.
    @discardableResult
    func perform(_ command: StructureCommand) async throws -> CommandID
    /// ``perform(_:)-(StructureCommand)`` for something the user began for `project` at `mark`, in an
    /// editor, a menu or a confirmation: a change of it, of a section of it or a sub-project in it. Another
    /// owner's project can have its ID since then, and would get it; this is decided before an encrypted
    /// account is asked and in the transaction that writes (issue #81). The default implementation performs
    /// it.
    /// - Returns: The command's ID, or `nil` when the ID stands for another project by now, or that of
    ///   another project it would write, or when the section is in another one. Nothing was written then.
    func perform(
        _ command: StructureCommand, enteredFor project: ProjectID, at mark: RestoreMark
    ) async throws -> CommandID?

    /// The pending appends of a task's note in clock order (issue #321): text added with
    /// ``appendToNote(_:text:appendID:)`` here or by another plain-text writer that no
    /// device holding the note's document has folded in yet. Yields the current list right
    /// away and again whenever it changes. The default yields an empty list once.
    func noteAppends(of taskID: TaskID) -> AsyncStream<[NoteAppend]>

    /// Adds `text` at the end of a task's note without replacing it (issue #321): one op
    /// `appends.<appendID>` (``NoteAppend``), queued like every other change, so it works
    /// offline. Not undoable: once a device holding the note's document has folded it in,
    /// it is part of the note. The default refuses with ``NoteAppendError/notAllowed``.
    /// - Throws: ``NoteAppendError``, or ``AppError`` when it cannot be stored.
    func appendToNote(_ taskID: TaskID, text: String, appendID: String) async throws

    /// The changes of a task and of its reminders that the server refused for good, with
    /// the values the user wanted (``RejectedChange``); `nil` when there are none (issue
    /// #299). What "Keep Server's Version" shows before ``discardRejectedChanges(of:)``.
    /// The default implementation has none.
    func rejectedChange(of taskID: TaskID) async throws -> RejectedChange?

    /// "Keep Server's Version" (issue #299): removes the refused changes of a task and of
    /// its reminders from this device. The task keeps the server's values, which it
    /// already shows, and no longer says "Change refused". Changes still waiting to be
    /// sent are kept. The default implementation does nothing.
    func discardRejectedChanges(of taskID: TaskID) async throws

    /// How many tasks with changes that were not sent yet were deleted because the server
    /// purged them or their shared project left the account, since the user last
    /// dismissed the notice (``dismissPurgedUnsentChanges()``): 0 for none (issue #299).
    /// The changes are not kept, only this count. Yields the current value right away and
    /// again whenever it changes, without repeats. The default implementation yields 0
    /// once.
    func purgedUnsentChanges() -> AsyncStream<Int>

    /// Dismisses the notice of ``purgedUnsentChanges()``, which then yields 0 until the
    /// next such purge. The default implementation does nothing.
    func dismissPurgedUnsentChanges() async

    /// The warning that shared projects were removed from this device because a server
    /// restore ended the account's access to them (issue #81); `nil` for none. Kept in the
    /// account that lost them, also over a relaunch, until it is dismissed or the projects
    /// are back. Yields the current value right away and again whenever it changes, without
    /// repeats. The default implementation yields none once.
    func restoreAccessNotice() -> AsyncStream<RestoreAccessNotice?>

    /// Dismisses that warning. A later one, which has another ID, is not touched. The
    /// default implementation does nothing.
    func dismissRestoreAccessNotice(_ id: RestoreAccessNotice.ID) async

    /// An incomplete move or Undo may leave a task in both shared projects or one in the
    /// Trash (issue #81). Kept in the account that made the move, also over a
    /// relaunch, until it is dismissed. Yields the current value right away and again whenever
    /// it changes, without repeats. The default implementation yields none once.
    func stoppedMoveNotice() -> AsyncStream<StoppedMoveNotice?>

    /// Dismisses that notice. A later one, which has another ID, is not touched. The default
    /// implementation does nothing.
    func dismissStoppedMoveNotice(_ id: StoppedMoveNotice.ID) async

    /// The changes to projects, sections and labels that the server refused for good, with
    /// what the user entered, oldest first (issue #26). The lists show the server's version
    /// again and nothing is sent a second time. A change is listed only in the account that
    /// made it and only while its item is still in that account. Yields the current value
    /// right away and again whenever it changes, without repeats. The default
    /// implementation yields none once.
    func refusedStructureChanges() -> AsyncStream<[RefusedStructureChange]>

    /// Discards what the user entered for the refused change of command `id`: its notice
    /// goes. The default implementation does nothing.
    func dismissRefusedStructureChange(_ id: CommandID) async
}

/// Sync status of a repository.
public struct RepositoryStatus: Hashable, Sendable {
    /// `true` while the server cannot be reached; local reads and writes still work.
    public var isOffline: Bool
    /// Changes stored locally but not yet confirmed by the server.
    public var pendingChangeCount: Int
    /// Changes whose sync failed (shown as "Not synced" with Retry).
    public var failedChangeCount: Int
    /// The last time the server confirmed all pending changes, if ever.
    public var lastSyncedAt: Date?
    /// The most recent sync failure, if any, for the error banner.
    public var lastError: AppError?

    public init(
        isOffline: Bool = false,
        pendingChangeCount: Int = 0,
        failedChangeCount: Int = 0,
        lastSyncedAt: Date? = nil,
        lastError: AppError? = nil
    ) {
        self.isOffline = isOffline
        self.pendingChangeCount = pendingChangeCount
        self.failedChangeCount = failedChangeCount
        self.lastSyncedAt = lastSyncedAt
        self.lastError = lastError
    }
}

extension Repository {
    /// Simple test doubles have no persistent field history.
    public func completionRevisions(of ids: [TaskID]) async throws -> [TaskID: CompletionRevision] { [:] }

    public func performCompletion(_ command: Command, ifUnchangedSince revision: CompletionRevision) async throws
        -> Bool
    {
        guard case .complete = command,
            try await completionRevisions(of: [command.taskID])[command.taskID] == revision
        else { return false }
        try await perform(command)
        return true
    }

    public func reminderSnapshot() async throws -> ReminderSnapshot { ReminderSnapshot() }
    public var reminderRevision: UInt64 { 0 }
    public func reminderChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    public func sectionChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }

    public func trash() -> AsyncStream<[TrashItem]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    public func restore(_ item: TrashItem.ID) async throws { throw TrashRestoreError.unavailable }

    /// Only today: for a repository that does not look ahead.
    public func todayAhead(days: Int) -> AsyncStream<TodayAhead> { today().mapDistinct { TodayAhead($0) } }
    public func todayRows() -> AsyncStream<TodayBuckets> { today() }
    public func upcomingRows() -> AsyncStream<[UpcomingDay]> { upcoming() }
    public func subtaskRows() -> AsyncStream<[TaskItem]> { AsyncStream { $0.finish() } }
    public func subtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        subtasks(of: taskID).mapDistinct { $0.map { SubtaskChecklist.Row(task: $0) } }
    }
    public func inboxRows() -> AsyncStream<[TaskItem]> { inbox() }
    public func plannedRows() -> AsyncStream<[TaskItem]> { planned() }
    public func assignedRows() -> AsyncStream<[TaskItem]> { assignedToMe() }
    public func labelRows(_ id: LabelID) -> AsyncStream<[TaskItem]> { labelTasks(id) }
    public func labelCounts() -> AsyncStream<[LabelID: Int]> {
        LabelRowCounts.stream(of: labels()) { labelRows($0) }
    }
    public func projectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]> { project(id) }
    public func groupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]> { groupedProject(id) }
    public func searchRows(_ text: String) -> AsyncStream<[TaskItem]> { search(text) }
    public func sidebarCounts() -> AsyncStream<OpenTaskCounts> { openTaskCounts() }
    public func completedTaskCounts() -> AsyncStream<[ProjectID: Int]> { AsyncStream { $0.finish() } }

    public func localDataHealth() -> AsyncStream<LocalDataHealth> {
        AsyncStream { continuation in
            continuation.yield(.healthy)
            continuation.finish()
        }
    }

    public func retryLocalReads() {}

    public func taskOrigin(_ id: TaskID) -> AsyncStream<TaskOrigin> {
        AsyncStream { continuation in
            continuation.yield(.absent)
            continuation.finish()
        }
    }

    public func currentTask(_ id: TaskID) async throws -> TaskItem? {
        try await Self.first(of: task(id)) ?? nil
    }

    public func currentSubtasks(of taskID: TaskID) async throws -> [TaskItem] {
        try await Self.first(of: subtasks(of: taskID)) ?? []
    }

    public func currentProjects() async throws -> [Project] {
        try await Self.first(of: projects()) ?? []
    }

    /// The first value of ``labels()``.
    public func currentLabels() async throws -> [TaskLabel] {
        try await Self.first(of: labels()) ?? []
    }

    public func currentSections(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try await Self.first(of: sections(projectID)) ?? []
    }

    /// The first value of `stream`; `nil` when it ends without one.
    /// - Throws: `CancellationError`, so that a cancelled read is not taken for "nothing".
    private static func first<Value: Sendable>(of stream: AsyncStream<Value>) async throws -> Value? {
        for await value in stream { return value }
        try Task.checkCancellation()
        return nil
    }

    /// Midnight: for a repository without a day start.
    public var dayStartMinutes: Int { 0 }

    /// Never: for a repository whose day does not move on by itself.
    public func dayChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }

    /// No structure changes: for a repository that cannot write them.
    @discardableResult
    public func perform(_ command: StructureCommand) async throws -> CommandID {
        throw StructureError.notAllowed
    }

    public func perform(
        _ command: StructureCommand, enteredFor project: ProjectID, at mark: RestoreMark
    ) async throws -> CommandID? {
        try await perform(command)
    }

    /// No appends.
    public func noteAppends(of taskID: TaskID) -> AsyncStream<[NoteAppend]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    /// No appends.
    public func appendToNote(_ taskID: TaskID, text: String, appendID: String) async throws {
        throw NoteAppendError.notAllowed
    }

    /// No workspaces: for a repository that does not know them.
    public func workspaces() -> AsyncStream<[Workspace]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    /// No replacements: for a repository that copies no tasks.
    public func replacement(of id: TaskID) async -> TaskID? { nil }

    /// Nothing kept aside: for a repository whose server is never restored.
    public func withheldKeys(of id: TaskID) async throws -> Set<String> { [] }

    /// Never: for a repository whose server is never restored.
    public func undoReachChanges() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
    public func undosOutOfReach(among steps: Set<CommandID>) async throws -> Set<CommandID> { [] }
    public func isKeptAway(
        tasks: Set<TaskID>, projects: Set<ProjectID>, since mark: RestoreMark
    ) async throws -> Bool { false }
    public func performUnlessKeptAway(
        _ command: Command, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        guard let opened else { return try await perform(command) }
        return try await perform(command, on: opened)
    }
    public func performUnlessKeptAway(_ command: Command, since mark: RestoreMark) async throws -> CommandID? {
        try await performUnlessKeptAway(command, since: mark, on: nil)
    }
    public func actOnOccurrenceUnlessKeptAway(
        _ action: OccurrenceAction, since mark: RestoreMark, on opened: OpenedTask?
    ) async throws -> CommandID? {
        guard let opened else { return try await actOnOccurrence(action) }
        return try await actOnOccurrence(action, on: opened)
    }
    public func actOnOccurrenceUnlessKeptAway(
        _ action: OccurrenceAction, since mark: RestoreMark
    ) async throws -> CommandID? {
        try await actOnOccurrenceUnlessKeptAway(action, since: mark, on: nil)
    }
    public func restoreMark() async throws -> RestoreMark { RestoreMark() }
    public func create(
        _ task: TaskItem, id: CommandID, chosenAt mark: RestoreMark, isKnown: Bool
    ) async throws -> CommandID {
        try await perform(.create(id: id, task: task))
    }
    public func perform(_ command: Command, chosenAt mark: RestoreMark) async throws -> CommandID? {
        try await perform(command)
    }
    public func namesakes() -> AsyncStream<[TaskID: TaskNamesake]> {
        AsyncStream { continuation in
            continuation.yield([:])
            continuation.finish()
        }
    }
    public func isAnother(_ shown: ShownTask) async throws -> Bool { false }
    public func perform(
        _ command: Command, for shown: ShownTask, ifUnchangedSince revision: CompletionRevision?
    ) async throws -> Bool {
        if let revision { return try await performCompletion(command, ifUnchangedSince: revision) }
        try await perform(command)
        return true
    }

    /// No team data, once: for a repository that does not know it.
    public func team() -> AsyncStream<Team> {
        AsyncStream { continuation in
            continuation.yield(.none)
            continuation.finish()
        }
    }

    /// No picture: for a repository without profile pictures.
    public func avatar(of user: UserID, version: Int?) async -> Data? { nil }

    /// Not known: for a repository without profile pictures.
    public func refreshedOwnAvatarVersion() async -> Int? { nil }

    /// Not known, once: for a repository without profile pictures.
    public func ownAvatarVersion() -> AsyncStream<Int?> {
        AsyncStream { continuation in
            continuation.yield(nil)
            continuation.finish()
        }
    }

    /// Nothing assigned, once: for a repository that does not know assignees.
    public func assignedToMe() -> AsyncStream<[TaskItem]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    /// No comments, once: for a repository that does not know them.
    public func comments(of taskID: TaskID) -> AsyncStream<[TaskComment]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    /// No day order, once: for a repository without the account's synced preferences.
    public func dayOrder() -> AsyncStream<DayOrderSettings> {
        AsyncStream { continuation in
            continuation.yield(.none)
            continuation.finish()
        }
    }

    /// Others' tasks hidden, once: for a repository without the account's synced switch.
    public func showsOthersTasks() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            continuation.yield(false)
            continuation.finish()
        }
    }

    /// Nothing to write: for a repository without the account's synced switch.
    public func setShowsOthersTasks(_ shows: Bool) async throws {}

    /// No app allowed, once: for a repository without the account's synced list.
    public func appLinks() -> AsyncStream<AppLinkSettings> {
        AsyncStream { continuation in
            continuation.yield(.none)
            continuation.finish()
        }
    }

    public func currentAppLinks() async throws -> AppLinkSettings {
        try await Self.first(of: appLinks()) ?? AppLinkSettings.none
    }

    /// Nothing to write: for a repository without the account's synced list.
    public func changeAppLinks(_ change: AppLinkChange) async throws {}

    /// The current ``showsOthersTasks()``, once.
    public func currentShowsOthersTasks() async -> Bool {
        for await value in showsOthersTasks() { return value }
        return false
    }

    /// The current ``team()``, once.
    public func currentTeam() async -> Team {
        for await value in team() { return value }
        return .none
    }

    /// Maps on, once: for a repository without the user's synced switch.
    public func showsMaps() -> AsyncStream<Bool> {
        AsyncStream { continuation in
            continuation.yield(true)
            continuation.finish()
        }
    }

    public var supportsServerQuickAddParsing: Bool { false }

    /// No server to ask.
    public func parseQuickAdd(_ line: String, today: CalendarDay, now: WallTime) async throws -> QuickAddParseAnswer? {
        nil
    }

    /// Nothing refused: for a repository without a server.
    public func rejectedChange(of taskID: TaskID) async throws -> RejectedChange? { nil }

    /// Nothing to discard.
    public func discardRejectedChanges(of taskID: TaskID) async throws {}

    /// Nothing purged, once.
    public func purgedUnsentChanges() -> AsyncStream<Int> {
        AsyncStream { continuation in
            continuation.yield(0)
            continuation.finish()
        }
    }

    /// No notice to dismiss.
    public func dismissPurgedUnsentChanges() async {}

    /// No server to restore.
    public func restoreAccessNotice() -> AsyncStream<RestoreAccessNotice?> {
        AsyncStream { continuation in
            continuation.yield(nil)
            continuation.finish()
        }
    }

    /// No warning to dismiss.
    public func dismissRestoreAccessNotice(_ id: RestoreAccessNotice.ID) async {}

    /// No move that waits for a server.
    public func stoppedMoveNotice() -> AsyncStream<StoppedMoveNotice?> {
        AsyncStream { continuation in
            continuation.yield(nil)
            continuation.finish()
        }
    }

    /// No notice to dismiss.
    public func dismissStoppedMoveNotice(_ id: StoppedMoveNotice.ID) async {}

    public func refusedStructureChanges() -> AsyncStream<[RefusedStructureChange]> {
        AsyncStream { continuation in
            continuation.yield([])
            continuation.finish()
        }
    }

    /// No notice to dismiss.
    public func dismissRefusedStructureChange(_ id: CommandID) async {}

    /// No server to ask.
    public func searchPlaces(_ query: String, language: String) async throws(PlaceSearchError)
        -> [PlaceSearchResult]
    {
        throw .unavailable
    }

    /// The current ``weekStart()``, once.
    public func currentWeekStart() async -> WeekStart {
        for await value in weekStart() { return value }
        return .system
    }

    /// Every subtask of a task at any depth, as stored now: each direct subtask of
    /// ``subtasks(of:)`` in list order, followed by its own subtree (depth first, so a
    /// parent always comes before its children). Each task is listed once, and the task
    /// itself never, even when the stored tree has a cycle (sync does not reject one,
    /// server-contract.md "Trees").
    /// - Throws: `CancellationError` when the calling task is cancelled, and the local
    ///   copy's error when it cannot be read, rather than returning part of the tree.
    public func subtree(of taskID: TaskID) async throws -> [TaskItem] {
        var result: [TaskItem] = []
        var seen: Set<TaskID> = [taskID]
        var pending = try await currentSubtasks(of: taskID).reversed() as [TaskItem]
        while let next = pending.popLast() {
            guard seen.insert(next.id).inserted else { continue }
            result.append(next)
            pending.append(contentsOf: try await currentSubtasks(of: next.id).reversed())
        }
        return result
    }

    /// The current ``keepsOpenSubtasks()``, once.
    public func currentKeepsOpenSubtasks() async -> Bool {
        for await value in keepsOpenSubtasks() { return value }
        return false
    }

    /// Creates a task from a draft in one step (Quick Add, Watch dictation).
    /// - Returns: the ID of the `create` command.
    @discardableResult
    public func create(
        _ draft: TaskDraft,
        taskID: TaskID = .generate(),
        commandID: CommandID = .generate(),
        at now: Date = Date()
    ) async throws -> CommandID {
        let task = TaskItem(draft: draft, id: taskID, createdAt: now)
        return try await perform(.create(id: commandID, task: task))
    }
}
