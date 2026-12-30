import Foundation
import OpenTodoModel

/// The durable working copy of the server's data plus the outbox of local changes
/// (docs/architecture.md, "Data flow"). Used by `LiveRepository` (WP-23) and the
/// `SyncEngine` (WP-30); the UI never sees it directly.
///
/// - **Writes** run in one transaction each, through ``write(_:)``: everything in
///   the closure is committed together, or nothing is (a thrown error, or a crash,
///   rolls back). The composite operations on ``LocalStoreTransaction`` build on it:
///   ``LocalStoreTransaction/applyLocalChange(_:)`` (rows + enqueued ops) and
///   ``LocalStoreTransaction/applyServerChanges(_:)`` (acks, pulled ops and rows,
///   purges, cursor and generation). The same operations are available directly on
///   the store as `async` methods.
/// - **Reads** never wait on the network. Snapshot reads return the current state;
///   `observe…` streams yield the current snapshot right away and a new one after
///   every committed change that may affect it. Cancel the iterating task to stop.
///   A stream does not end when its query fails, and a list leaves out a task that cannot
///   be read (``observeDataHealth()`` reports both). Snapshot reads throw instead: use
///   them for a single answer and for everything a write depends on.
/// - **Lists** follow the Repository contract: open, non-deleted tasks in list order
///   `(position, id)`; tasks of a deleted project are hidden everywhere. Sections and
///   labels: deleted ones are hidden, and so are the sections of a deleted project.
/// - ``TaskItem/syncState`` is derived from the outbox on every read: failed, else
///   rejected, else not synced while the task has ops in the outbox, else synced. The
///   ops of the task's reminders count as the task's (issue #22). The value passed in
///   when writing a task is ignored.
/// - Dates are kept at millisecond precision, as on the server.
///
/// Implementations: ``InMemoryLocalStore`` and ``SQLiteLocalStore``.
public protocol LocalStore: Sendable {
    /// Runs `body` in one write transaction and commits it, or rolls it back when
    /// `body` throws. Observers are notified after the commit.
    func write<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R

    /// Runs `body` on one consistent snapshot of the committed state, without taking the
    /// store's single writer: it neither waits for a sync exchange that is being stored nor
    /// holds up a local change. `body` must only read; whatever it writes is refused or
    /// discarded, and observers are never notified.
    func read<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R

    // MARK: Snapshot reads

    /// The task with `id`, tombstones included.
    func task(_ id: TaskID) async throws -> TaskItem?
    /// The task with `id`, open or completed, with its sync state; `nil` when it is unknown,
    /// deleted or in a deleted project (issue #136).
    func visibleTaskSnapshot(_ id: TaskID) async throws -> TaskItem?
    /// Open tasks due today or overdue, bucketed by ``TodayBucketing``.
    ///
    /// Like every list, count and search below, and like the reminders, it leaves out the open
    /// subtasks of a completed task (``KeptSubtasks``, issue #136).
    func todaySnapshot(now: Date, calendar: Calendar) async throws -> TodayBuckets
    /// Open tasks due after today, grouped by day with ``UpcomingGrouping``.
    func upcomingSnapshot(now: Date, calendar: Calendar) async throws -> [UpcomingDay]
    /// Open-task counts of the Inbox, Today and each project (``OpenTaskCounts``), with
    /// the same rules as the lists they count.
    func openTaskCountsSnapshot(now: Date, calendar: Calendar) async throws -> OpenTaskCounts
    /// Open Inbox tasks (``TaskItem/isInInbox``), in list order.
    func inboxSnapshot() async throws -> [TaskItem]
    /// Open tasks planned by a time sector and no due date (``SectorPlan/isPlanned(_:)``,
    /// issue #188), in list order, whether or not they have a project; tasks of a deleted
    /// project are hidden. Grouping them is ``SectorPlan``'s.
    func plannedSnapshot() async throws -> [TaskItem]
    /// Open tasks assigned to `user` (``TaskItem/assigneeID``, issue #159), with or without
    /// a project, however they are planned (deferred and Someday ones included), in list
    /// order; tasks of a deleted project are hidden. Assigned to me.
    func assignedSnapshot(to user: UserID) async throws -> [TaskItem]
    /// Projects that are not deleted, in list order.
    func projectsSnapshot() async throws -> [Project]
    /// Open tasks of one project, in list order. Empty for an unknown or deleted project.
    func projectSnapshot(_ id: ProjectID) async throws -> [TaskItem]
    /// Tasks (open first, then completed, never deleted) whose title or notes match
    /// `text`: every word of `text` must be the start of a word in the title or notes,
    /// ignoring case and diacritics. Empty when `text` has no words.
    func searchSnapshot(_ text: String) async throws -> [TaskItem]
    /// Sections of one project that are not deleted, in list order. Empty when the project
    /// is deleted (its sections are orphans and hidden).
    func sectionsSnapshot(_ projectID: ProjectID) async throws -> [ProjectSection]
    /// ``projectSnapshot(_:)`` grouped by ``sectionsSnapshot(_:)`` with
    /// ``SectionGrouping``: "No section" first, then each section in list order.
    func groupedProjectSnapshot(_ projectID: ProjectID) async throws -> [SectionGroup]
    /// Labels that are not deleted, in list order.
    func labelsSnapshot() async throws -> [TaskLabel]
    /// Open tasks carrying the label, in list order; tasks of a deleted project are hidden.
    /// Empty for an unknown or deleted label.
    func labelTasksSnapshot(_ id: LabelID) async throws -> [TaskItem]
    /// Saved locations that are not deleted, in list order (WP-45). Encrypted ones are
    /// included: the app shows them as encrypted.
    func placesSnapshot() async throws -> [Place]
    /// The reminders of a task that are not deleted, every kind, ordered by creation time
    /// and ID (WP-45). Empty for an unknown task.
    func remindersSnapshot(of taskID: TaskID) async throws -> [Reminder]

    /// Scheduling data shared by time and location reminders for this account.
    func reminderSnapshot() async throws -> ReminderSnapshot
    var reminderRevision: UInt64 { get }
    func reminderChanges() -> AsyncStream<Void>
    /// Signals every commit from now on that changed a section of any project, which
    /// ``reminderChanges()`` leaves out. Sends nothing at first; signals not taken yet count as
    /// one. Nothing is read for it, and a read that starts after a signal sees its commit.
    func sectionChanges() -> AsyncStream<Void>
    /// Every comment of a task, deleted ones included (a thread shows a placeholder for
    /// them), ordered by creation time and ID (issue #159). Empty for an unknown task.
    func commentsSnapshot(of taskID: TaskID) async throws -> [TaskComment]
    /// The direct subtasks of a task (`parent_id`, server-contract.md "Trees"), open and
    /// completed, never deleted, in list order `(position, id)` (issue #125). Only children
    /// in the parent's project count: they are what completing, moving or deleting the parent
    /// takes along. Empty for an unknown or deleted task; a task is never its own subtask.
    /// Tasks of a deleted project are hidden, as everywhere.
    func subtasksSnapshot(of taskID: TaskID) async throws -> [TaskItem]
    /// Outbox ops in outbox order.
    func pendingOps(_ filter: PendingOpFilter, limit: Int?) async throws -> [PendingOp]
    /// Counts for the sync status.
    func outboxSummary() async throws -> OutboxSummary
    /// Device ID, cursor, generation and clock.
    func syncCheckpoint() async throws -> SyncCheckpoint
    /// Every stored register, ordered by entity and field.
    func fieldRegisters() async throws -> [FieldRegister]
    /// Unsent drafts, oldest first.
    func drafts() async throws -> [Draft]
    /// Tasks completed today (``CompletedToday``: since the start of the account's day of
    /// `now` in `calendar`, which begins `dayStartMinutes` after midnight; most recently
    /// completed first, never deleted), without tasks of a deleted project (issue #75).
    func completedTodaySnapshot(now: Date, calendar: Calendar, dayStartMinutes: Int) async throws -> [TaskItem]
    /// The completed tasks in `scope` (``CompletedList``: most recently completed first,
    /// never deleted), without tasks of a deleted project (issue #89): the first `limit`
    /// of them and how many there are in all (``CompletedList/page(_:in:limit:)``, issue
    /// #168). Only the page's tasks are decoded.
    func completedSnapshot(_ scope: CompletedScope, limit: Int) async throws -> CompletedPage
    /// The ops of one command still in the outbox and its recorded outcome, read
    /// together (issue #75; ``CommandRecord/syncState``).
    func commandRecord(_ id: CommandID) async throws -> CommandRecord

    // MARK: Observable queries

    /// Persistent screen observations may leave detail-only payloads out of their rows:
    /// the location, and all of a note but its plaintext start (enough for the row's
    /// notes preview; nothing of an end-to-end encrypted note). Read the whole task with
    /// ``task(_:)`` before editing it.
    func observeTodayRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<TodayBuckets>
    func observeUpcomingRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[UpcomingDay]>
    func observeInboxRows() -> AsyncStream<[TaskItem]>
    func observePlannedRows() -> AsyncStream<[TaskItem]>
    func observeAssignedRows(to user: UserID) -> AsyncStream<[TaskItem]>
    func observeLabelRows(_ id: LabelID) -> AsyncStream<[TaskItem]>
    func observeProjectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]>
    func observeGroupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]>
    func observeSearchRows(_ text: String) -> AsyncStream<[TaskItem]>

    /// The account-wide Spotlight projection, evaluated at the current logical day.
    func observeSpotlightTasks(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[TaskSummary]>

    /// ``todaySnapshot(now:calendar:)``, re-evaluated with `now()` after every change.
    /// It does not tick at midnight on its own.
    func observeToday(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<TodayBuckets>
    /// ``upcomingSnapshot(now:calendar:)``, re-evaluated with `now()` after every
    /// change. It does not tick at midnight on its own.
    func observeUpcoming(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[UpcomingDay]>
    /// The open counts of ``openTaskCountsSnapshot(now:calendar:)``, re-evaluated with
    /// `now()` after every change; ``OpenTaskCounts/completedProjects`` is `nil` here
    /// (``observeCompletedTaskCounts()``). It does not tick at midnight on its own.
    func observeOpenTaskCounts(
        calendar: Calendar, now: @escaping @Sendable () -> Date
    ) -> AsyncStream<OpenTaskCounts>
    /// The completed tasks per project (``OpenTaskCounts/completedProjects``) after every
    /// change. Counted apart from the open tasks, whose badges must not wait for a long
    /// history.
    func observeCompletedTaskCounts() -> AsyncStream<[ProjectID: Int]>
    /// ``inboxSnapshot()`` after every change.
    func observeInbox() -> AsyncStream<[TaskItem]>
    /// ``plannedSnapshot()`` after every change.
    func observePlanned() -> AsyncStream<[TaskItem]>
    /// ``assignedSnapshot(to:)`` after every change.
    func observeAssigned(to user: UserID) -> AsyncStream<[TaskItem]>
    /// ``projectsSnapshot()`` after every change.
    func observeProjects() -> AsyncStream<[Project]>
    /// ``projectSnapshot(_:)`` after every change.
    func observeProject(_ id: ProjectID) -> AsyncStream<[TaskItem]>
    /// ``searchSnapshot(_:)`` after every change.
    func observeSearch(_ text: String) -> AsyncStream<[TaskItem]>
    /// ``sectionsSnapshot(_:)`` after every change.
    func observeSections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]>
    /// ``groupedProjectSnapshot(_:)`` after every change.
    func observeGroupedProject(_ projectID: ProjectID) -> AsyncStream<[SectionGroup]>
    /// ``labelsSnapshot()`` after every change.
    func observeLabels() -> AsyncStream<[TaskLabel]>
    /// How many tasks ``labelTasksSnapshot(_:)`` lists for each label of ``labelsSnapshot()``, `0`
    /// included, after every change. An unreadable task counts as little as it is listed.
    func observeLabelCounts() -> AsyncStream<[LabelID: Int]>
    /// ``labelTasksSnapshot(_:)`` after every change.
    func observeLabelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]>
    /// ``placesSnapshot()`` after every change.
    func observePlaces() -> AsyncStream<[Place]>
    /// ``remindersSnapshot(of:)`` after every change.
    func observeReminders(of taskID: TaskID) -> AsyncStream<[Reminder]>
    /// ``commentsSnapshot(of:)`` after every change.
    func observeComments(of taskID: TaskID) -> AsyncStream<[TaskComment]>
    /// All visible subtask rows in list order, across all levels.
    func observeSubtaskRows() -> AsyncStream<[TaskItem]>
    /// ``subtasksSnapshot(of:)`` after every change.
    func observeSubtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]>
    /// What the task's detail lists under Subtasks, after every change (``SubtaskChecklist``). Empty
    /// for a task that is unknown, deleted or in a deleted project. Never for a decision to write.
    func observeSubtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]>
    /// ``visibleTaskSnapshot(_:)`` after every change that may affect it.
    func observeVisibleTask(_ id: TaskID) -> AsyncStream<TaskItem?>
    /// ``outboxSummary()`` after every change.
    func observeOutbox() -> AsyncStream<OutboxSummary>
    /// ``completedTodaySnapshot(now:calendar:dayStartMinutes:)``, re-evaluated with `now()`
    /// after every change. It does not tick at the day start on its own.
    func observeCompletedToday(
        calendar: Calendar, dayStartMinutes: Int, now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskItem]>
    /// ``completedSnapshot(_:limit:)`` after every change.
    func observeCompleted(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage>
    /// ``commandRecord(_:)`` after every change that may affect it.
    func observeCommandRecord(_ id: CommandID) -> AsyncStream<CommandRecord>

    /// What the observed queries cannot read, now and after every change of it.
    func observeDataHealth() -> AsyncStream<LocalDataHealth>
    /// Runs the failing observed queries again now, instead of at their next retry.
    func retryFailedReads()
}

extension LocalStore {
    /// A store that can always be read.
    public func observeDataHealth() -> AsyncStream<LocalDataHealth> {
        AsyncStream { continuation in
            continuation.yield(.healthy)
            continuation.finish()
        }
    }

    public func retryFailedReads() {}
}

/// The operations available inside one ``LocalStore/write(_:)`` transaction.
///
/// Implementations provide the primitive reads and writes below; the composite
/// operations (``applyLocalChange(_:)``, ``applyServerChanges(_:)`` and the outbox
/// bookkeeping) are shared by every implementation and built from them. A transaction
/// object is only valid inside the closure it was passed to.
public protocol LocalStoreTransaction {
    // MARK: Reads

    /// The task with `id`, tombstones included, with its derived sync state.
    func task(_ id: TaskID) throws -> TaskItem?
    /// The project with `id`, deleted or not.
    func project(_ id: ProjectID) throws -> Project?
    /// The project's tombstone, if it is deleted.
    func projectDeletedAt(_ id: ProjectID) throws -> Date?
    /// Every stored project that is not deleted, in no particular order (issue #320).
    func liveProjects() throws -> [Project]
    /// Projects and their deletion times, including rows hidden from active lists.
    func projectsWithDeletionDates() throws -> [(project: Project, deletedAt: Date?)]
    /// Tombstones and, when requested for traversal, live tasks that have a parent.
    func trashTasks(includingLiveChildren: Bool) throws -> [TaskItem]
    /// The tombstones the Trash lists: a task whose stored values cannot be decoded is left
    /// out, where ``trashTasks(includingLiveChildren:)`` throws (audit A-5).
    func listedTrashTasks() throws -> [TaskItem]
    /// The tasks that are not deleted whose `section_id` is `id`, open and completed, in
    /// no particular order (issue #320).
    func tasks(inSection id: SectionID) throws -> [TaskItem]
    /// The tasks that are not deleted that carry the label, open and completed, in no
    /// particular order (issue #320).
    func tasks(carryingLabel id: LabelID) throws -> [TaskItem]
    /// The section with `id`, deleted or not.
    func section(_ id: SectionID) throws -> ProjectSection?
    /// Every stored section, deleted ones included, in no particular order.
    func allSections() throws -> [ProjectSection]
    /// The label with `id`, deleted or not.
    func label(_ id: LabelID) throws -> TaskLabel?
    /// Every stored label, deleted ones included, in no particular order.
    func allLabels() throws -> [TaskLabel]
    /// The saved location with `id`, deleted or not (WP-45).
    func place(_ id: PlaceID) throws -> Place?
    /// Every stored saved location, deleted ones included, in no particular order.
    func allPlaces() throws -> [Place]
    /// The reminder with `id`, deleted or not (WP-45).
    func reminder(_ id: ReminderID) throws -> Reminder?
    /// Every stored reminder of a task, deleted ones included, ordered by creation time
    /// and ID.
    func reminders(ofTask taskID: TaskID) throws -> [Reminder]
    /// Every stored reminder that is not deleted, of every kind and also of a task that is not
    /// here, in no particular order.
    func liveReminders() throws -> [Reminder]
    /// The comment with `id`, deleted or not (issue #159).
    func comment(_ id: CommentID) throws -> TaskComment?
    /// Stored comments, including local drafts without confirmed registers.
    func comments(ofTask taskID: TaskID) throws -> [TaskComment]
    /// The server ID of the account that created a task, as the `actor` of its pulled
    /// `created_at` op named it (issue #159); `nil` when no such op was pulled since
    /// version 12 of the store (for example a task created on this device).
    func taskAuthor(_ id: TaskID) throws -> String?
    /// The outbox op with `id`.
    func pendingOp(_ id: OpID) throws -> PendingOp?
    /// Outbox ops in outbox order, at most `limit` (all for `nil`).
    func pendingOps(_ filter: PendingOpFilter, limit: Int?) throws -> [PendingOp]
    /// The register of one field.
    func fieldRegister(_ entity: EntityRef, field: String) throws -> FieldRegister?
    /// Every register, ordered by entity and field.
    func fieldRegisters() throws -> [FieldRegister]
    /// The registers of one entity, ordered by field (WP-30).
    func fieldRegisters(of entity: EntityRef) throws -> [FieldRegister]
    /// The registers of one field of every entity of a kind, ordered by entity ID
    /// (#77: a task's reminders by `reminder.task_id`, a series' occurrence records by
    /// `task.series_id`).
    func fieldRegisters(kind: EntityKind, field: String) throws -> [FieldRegister]
    func syncCheckpoint() throws -> SyncCheckpoint
    /// A value the sync engine keeps beside the checkpoint (`sync_meta`, WP-30), or `nil`.
    func syncMetadata(_ key: String) throws -> Data?
    /// Unsent drafts, oldest first.
    func drafts() throws -> [Draft]

    // MARK: Primitive writes

    /// Inserts or replaces a task row.
    func upsertTask(_ task: TaskItem) throws
    /// Inserts or replaces a project row; its tombstone is left as it is.
    func upsertProject(_ project: Project) throws
    /// Sets (or clears, with `nil`) a project's tombstone. No-op for an unknown project.
    func setProjectDeletedAt(_ id: ProjectID, _ deletedAt: Date?) throws
    /// Removes a task row for good (purge). Its ops and registers stay.
    func removeTask(_ id: TaskID) throws
    /// Removes a project row for good (purge). Its tasks stay.
    func removeProject(_ id: ProjectID) throws
    /// Inserts or replaces a section row, its tombstone included.
    func upsertSection(_ section: ProjectSection) throws
    /// Removes a section row for good (purge). Tasks that point at it stay.
    func removeSection(_ id: SectionID) throws
    /// Inserts or replaces a label row, its tombstone included.
    func upsertLabel(_ label: TaskLabel) throws
    /// Removes a label row for good (purge). Tasks that carry its ID keep it (hidden).
    func removeLabel(_ id: LabelID) throws
    /// Inserts or replaces a saved-location row, its tombstone included (WP-45).
    func upsertPlace(_ place: Place) throws
    /// Removes a saved-location row for good (purge). Task locations that link it keep
    /// their own values.
    func removePlace(_ id: PlaceID) throws
    /// Inserts or replaces a reminder row, its tombstone included (WP-45).
    func upsertReminder(_ reminder: Reminder) throws
    /// Removes a reminder row for good (purge).
    func removeReminder(_ id: ReminderID) throws
    /// Inserts or replaces a comment row, its tombstone included (issue #159).
    func upsertComment(_ comment: TaskComment) throws
    /// Removes a comment row for good (purge).
    func removeComment(_ id: CommentID) throws
    /// Records (or forgets, with `nil`) who created a task (``taskAuthor(_:)``).
    func setTaskAuthor(_ id: TaskID, _ accountID: String?) throws
    /// Appends `op` to the outbox, assigning the next ``PendingOp/sequence``.
    /// Throws ``LocalStoreError/duplicateOpID(_:)`` if the ID is already there.
    @discardableResult
    func insertPendingOp(_ op: PendingOp) throws -> PendingOp
    /// Removes outbox ops; unknown IDs are ignored.
    func removePendingOps(_ ids: [OpID]) throws
    /// Sets the status of outbox ops; unknown IDs are ignored.
    func setStatus(_ status: PendingOpStatus, ofOps ids: [OpID]) throws
    /// Adds one to ``PendingOp/attempts`` of outbox ops; unknown IDs are ignored.
    func incrementAttempts(ofOps ids: [OpID]) throws
    /// Writes a register unconditionally.
    func writeFieldRegister(_ register: FieldRegister) throws
    /// Removes every register of an entity.
    func removeFieldRegisters(of entity: EntityRef) throws
    func setSyncCheckpoint(_ checkpoint: SyncCheckpoint) throws
    /// Stores (or removes, with `nil`) a sync engine value (`sync_meta`, WP-30).
    func setSyncMetadata(_ value: Data?, for key: String) throws
    /// Sets ``PendingOp/ts`` of outbox ops; unknown IDs are ignored. Only for ops the
    /// server refused without storing them (`clock_skew`), which are re-sent with the
    /// same IDs and a corrected timestamp (WP-30).
    func setTimestamp(_ ts: Int64, ofOps ids: [OpID]) throws
    /// Inserts or replaces a draft.
    func saveDraft(_ draft: Draft) throws
    /// Removes a draft; unknown IDs are ignored.
    func removeDraft(_ id: DraftID) throws

    /// Marks a named point inside a composite operation. Stores let tests fail here to
    /// simulate a crash mid-transaction; otherwise it does nothing.
    func checkpoint(_ step: WriteStep) throws
}

// MARK: - Composite operations (shared by every implementation)

extension LocalStoreTransaction {
    /// Issues the next hybrid-logical-clock timestamp and persists the clock.
    public func nextTimestamp(now: Date) throws -> Int64 {
        var state = try syncCheckpoint()
        let ts = state.clock.tick(now: now)
        try setSyncCheckpoint(state)
        return ts
    }

    /// Enqueues `ops` in order with one shared clock tick and this device's ID.
    @discardableResult
    public func enqueue(_ ops: [LocalOp], commandID: CommandID?, now: Date) throws -> [PendingOp] {
        guard !ops.isEmpty else { return [] }
        let ts = try nextTimestamp(now: now)
        let device = try syncCheckpoint().deviceID
        var seen = Set<OpID>()
        return try ops.map { op in
            guard seen.insert(op.id).inserted, try pendingOp(op.id) == nil else {
                throw LocalStoreError.duplicateOpID(op.id)
            }
            return try insertPendingOp(PendingOp(
                id: op.id, commandID: commandID, entity: op.entity, field: op.field,
                value: op.value, ts: ts, device: device, createdAt: now))
        }
    }

    /// Removes the ops of a command that has not been sent (undo of an unsynced
    /// command). Throws ``LocalStoreError/commandNotCancellable(_:)`` and removes
    /// nothing if the command has no ops in the outbox or any op may have been sent.
    @discardableResult
    public func cancelUnsentOps(of commandID: CommandID) throws -> [PendingOp] {
        let ops = try pendingOps(.command(commandID), limit: nil)
        guard !ops.isEmpty, ops.allSatisfy({ $0.attempts == 0 && !$0.status.isRejected }) else {
            throw LocalStoreError.commandNotCancellable(commandID)
        }
        try removePendingOps(ops.map(\.id))
        try recordOutcomes([(commandID, .cancelled)])
        return ops
    }

    /// Applies a change made on this device in the current transaction: cancels the
    /// ops of an undone command, writes the rows, enqueues the ops (one clock tick),
    /// clears earlier refusals of the entities it changes and removes consumed drafts.
    /// - Returns: the enqueued ops.
    @discardableResult
    public func applyLocalChange(_ change: LocalChange) throws -> [PendingOp] {
        if let cancelled = change.cancelling {
            try cancelUnsentOps(of: cancelled)
        }
        for task in change.tasks { try upsertTask(task) }
        for project in change.projects { try upsertProject(project) }
        for reminder in change.reminders { try upsertReminder(reminder) }
        for comment in change.comments { try upsertComment(comment) }
        try checkpoint(.localRowsWritten)

        // A new edit supersedes an earlier refusal of the same entity.
        for entity in Set(change.ops.map(\.entity)) {
            let refused = try pendingOps(.entity(entity), limit: nil).filter(\.status.isRejected)
            try removePendingOps(refused.map(\.id))
        }
        let enqueued = try enqueue(change.ops, commandID: change.commandID, now: change.now)
        if enqueued.isEmpty, let command = change.commandID {
            // Issue #75: a command without ops has nothing to confirm.
            try recordOutcomes([(command, .nothingToSend)])
        }
        try checkpoint(.localOpsEnqueued)

        for id in change.removingDrafts { try removeDraft(id) }
        return enqueued
    }

    /// Records `register` if it wins over the stored one (winner rule).
    /// - Returns: `true` when it was stored.
    @discardableResult
    public func recordFieldRegister(_ register: FieldRegister) throws -> Bool {
        if let current = try fieldRegister(register.entity, field: register.field),
           !register.wins(over: current)
        {
            return false
        }
        try writeFieldRegister(register)
        if register.field == AppLinkTrust.field, register.entity == .userPreferences {
            try AppLinkTrust.reconcile(register.value, in: self)
        }
        return true
    }

    /// Removes acknowledged ops from the outbox and records their values as registers.
    /// Unknown IDs (already removed, for example on a replay after a crash) are ignored.
    /// A command whose last op leaves the outbox this way is recorded as
    /// ``CommandOutcome/confirmed`` (issue #75), unless one of its ops was refused.
    public func acknowledgeOps(_ ids: [OpID]) throws {
        var commands: [CommandID] = []
        for id in ids {
            guard let op = try pendingOp(id) else { continue }
            try recordFieldRegister(op.register)
            try removePendingOps([id])
            if let command = op.commandID, !commands.contains(command) { commands.append(command) }
        }
        let done = try commands.filter { try pendingOps(.command($0), limit: 1).isEmpty }
        try recordOutcomes(done.map { ($0, .confirmed) })
    }

    /// Marks ops as handed to the network. They can no longer be cancelled.
    public func markOpsSent(_ ids: [OpID]) throws {
        try incrementAttempts(ofOps: ids)
    }

    /// Marks ops as failed (kept, not sent until ``retryFailedOps()``).
    public func markOpsFailed(_ ids: [OpID], error: AppError) throws {
        try setStatus(.failed(error), ofOps: ids)
    }

    /// Marks ops as refused for good, and records their commands as
    /// ``CommandOutcome/rejected(reason:)`` (issue #75), so the refusal outlives the ops.
    public func markOpsRejected(_ rejections: [OpRejection]) throws {
        var outcomes: [(CommandID, CommandOutcome)] = []
        for rejection in rejections {
            let op = try pendingOp(rejection.opID)
            if let command = op?.commandID {
                outcomes.append((command, .rejected(reason: rejection.reason)))
            }
            if let op, op.field == AppLinkTrust.field, op.entity == .userPreferences {
                try AppLinkTrust.reconcile(fieldRegister(op.entity, field: op.field)?.value, in: self)
            }
            try setStatus(.rejected(reason: rejection.reason), ofOps: [rejection.opID])
        }
        try recordOutcomes(outcomes)
    }

    /// Makes every failed op sendable again (the "Retry" action).
    public func retryFailedOps() throws {
        let failed = try pendingOps(.all, limit: nil).filter(\.status.isFailed)
        try setStatus(.pending, ofOps: failed.map(\.id))
    }

    /// Removes an entity for good: its row (tasks, projects, sections, labels, saved
    /// locations, reminders and comments; a task's author and its recovered note texts too),
    /// its registers and its outbox ops.
    public func purge(_ entity: EntityRef) throws {
        switch entity.kind {
        case .task:
            try removeTask(TaskID(entity.id))
            try setTaskAuthor(TaskID(entity.id), nil)
            try removeRecoveredNotes(for: TaskID(entity.id))
        case .project: try removeProject(ProjectID(entity.id))
        case .section: try removeSection(SectionID(entity.id))
        case .label: try removeLabel(LabelID(entity.id))
        case .place: try removePlace(PlaceID(entity.id))
        case .reminder: try removeReminder(ReminderID(entity.id))
        case .comment: try removeComment(CommentID(entity.id))
        case EntityRef.userPreferences.kind where entity == .userPreferences:
            try setSyncMetadata(nil, for: AppLinkTrust.key)
        default: break
        }
        try removeFieldRegisters(of: entity)
        try removePendingOps(pendingOps(.entity(entity), limit: nil).map(\.id))
    }

    /// Applies the result of one sync exchange in the current transaction, in this
    /// order: acks and refusals; pulled ops (registers, clock); rows (tasks, projects,
    /// sections, labels, saved locations, reminders) and project tombstones; purges;
    /// cursor, generation and sync time.
    ///
    /// Applying the same changes again is harmless: acks of removed ops and rows that
    /// are already stored change nothing, and the cursor does not move backwards.
    /// - Throws: ``LocalStoreError/cursorRegressed(stored:received:)`` or
    ///   ``LocalStoreError/generationChanged(stored:received:)``; nothing is applied.
    public func applyServerChanges(_ changes: ServerChanges) throws {
        var state = try syncCheckpoint()
        if let received = changes.generation, let stored = state.generation, received != stored {
            throw LocalStoreError.generationChanged(stored: stored, received: received)
        }

        try acknowledgeOps(changes.acknowledged)
        try markOpsRejected(changes.rejected)
        try checkpoint(.serverAcksApplied)

        for op in changes.ops {
            try recordFieldRegister(op.register)
        }
        for task in changes.tasks { try upsertTask(task) }
        for project in changes.projects { try upsertProject(project) }
        for tombstone in changes.projectTombstones {
            try setProjectDeletedAt(tombstone.projectID, tombstone.deletedAt)
        }
        for section in changes.sections { try upsertSection(section) }
        for label in changes.labels { try upsertLabel(label) }
        for place in changes.places { try upsertPlace(place) }
        for reminder in changes.reminders { try upsertReminder(reminder) }
        try checkpoint(.serverRowsWritten)

        for entity in changes.purged { try purge(entity) }
        try checkpoint(.serverPurgesApplied)

        // Re-read: acks and registers do not touch the checkpoint, but stay safe.
        state = try syncCheckpoint()
        guard changes.cursor >= state.cursor else {
            throw LocalStoreError.cursorRegressed(stored: state.cursor, received: changes.cursor)
        }
        state.cursor = changes.cursor
        if state.generation == nil { state.generation = changes.generation }
        for op in changes.ops { state.clock.observe(op.ts) }
        if let syncedAt = changes.syncedAt { state.lastSyncedAt = syncedAt.millisecondPrecision }
        try setSyncCheckpoint(state)
        try checkpoint(.serverCursorAdvanced)
    }

    /// Handles a changed server generation (server restored from a backup) in the
    /// current transaction: every register is re-emitted as a new op with a new ID and
    /// its stored `ts` and `device`, appended after the kept outbox; the cursor is set
    /// to 0 and the new generation stored (server-contract.md, "Cursor semantics").
    /// - Returns: the re-emitted ops.
    @discardableResult
    public func resetForNewGeneration(_ generation: String, now: Date) throws -> [PendingOp] {
        let reemitted = try fieldRegisters().map { register in
            try insertPendingOp(PendingOp(
                id: .generate(), entity: register.entity, field: register.field,
                value: register.value, ts: register.ts, device: register.device, createdAt: now))
        }
        var state = try syncCheckpoint()
        state.cursor = 0
        state.generation = generation
        try setSyncCheckpoint(state)
        return reemitted
    }

    /// Stores the clock offset adopted from the server's time.
    public func setClockOffset(_ offset: Int64) throws {
        var state = try syncCheckpoint()
        state.clock.offset = offset
        try setSyncCheckpoint(state)
    }
}

// MARK: - Convenience on the store

extension LocalStore {
    public func observeTodayRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<TodayBuckets> {
        observeToday(calendar: calendar, now: now)
    }

    public func observeUpcomingRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[UpcomingDay]> {
        observeUpcoming(calendar: calendar, now: now)
    }

    public func observeInboxRows() -> AsyncStream<[TaskItem]> {
        observeInbox()
    }

    public func observePlannedRows() -> AsyncStream<[TaskItem]> {
        observePlanned()
    }

    public func observeAssignedRows(to user: UserID) -> AsyncStream<[TaskItem]> {
        observeAssigned(to: user)
    }

    public func observeLabelRows(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        observeLabelTasks(id)
    }

    public func observeProjectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        observeProject(id)
    }

    public func observeGroupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]> {
        observeGroupedProject(id)
    }

    public func observeSearchRows(_ text: String) -> AsyncStream<[TaskItem]> {
        observeSearch(text)
    }

    /// ``LocalStoreTransaction/applyLocalChange(_:)`` in its own transaction.
    @discardableResult
    public func applyLocalChange(_ change: LocalChange) async throws -> [PendingOp] {
        try await write { try $0.applyLocalChange(change) }
    }

    /// ``LocalStoreTransaction/applyServerChanges(_:)`` in its own transaction.
    public func applyServerChanges(_ changes: ServerChanges) async throws {
        try await write { try $0.applyServerChanges(changes) }
    }

    /// ``LocalStoreTransaction/acknowledgeOps(_:)`` in its own transaction.
    public func acknowledgeOps(_ ids: [OpID]) async throws {
        try await write { try $0.acknowledgeOps(ids) }
    }

    /// ``LocalStoreTransaction/markOpsSent(_:)`` in its own transaction.
    public func markOpsSent(_ ids: [OpID]) async throws {
        try await write { try $0.markOpsSent(ids) }
    }

    /// ``LocalStoreTransaction/markOpsFailed(_:error:)`` in its own transaction.
    public func markOpsFailed(_ ids: [OpID], error: AppError) async throws {
        try await write { try $0.markOpsFailed(ids, error: error) }
    }

    /// ``LocalStoreTransaction/markOpsRejected(_:)`` in its own transaction.
    public func markOpsRejected(_ rejections: [OpRejection]) async throws {
        try await write { try $0.markOpsRejected(rejections) }
    }

    /// ``LocalStoreTransaction/retryFailedOps()`` in its own transaction.
    public func retryFailedOps() async throws {
        try await write { try $0.retryFailedOps() }
    }

    /// Removes outbox ops (for example a refusal the user has seen).
    public func removePendingOps(_ ids: [OpID]) async throws {
        try await write { try $0.removePendingOps(ids) }
    }

    /// ``LocalStoreTransaction/cancelUnsentOps(of:)`` in its own transaction.
    @discardableResult
    public func cancelUnsentOps(of commandID: CommandID) async throws -> [PendingOp] {
        try await write { try $0.cancelUnsentOps(of: commandID) }
    }

    /// ``LocalStoreTransaction/resetForNewGeneration(_:now:)`` in its own transaction.
    @discardableResult
    public func resetForNewGeneration(_ generation: String, now: Date) async throws -> [PendingOp] {
        try await write { try $0.resetForNewGeneration(generation, now: now) }
    }

    /// ``LocalStoreTransaction/setClockOffset(_:)`` in its own transaction.
    public func setClockOffset(_ offset: Int64) async throws {
        try await write { try $0.setClockOffset(offset) }
    }

    /// Issues the next clock timestamp in its own transaction.
    public func nextTimestamp(now: Date) async throws -> Int64 {
        try await write { try $0.nextTimestamp(now: now) }
    }

    /// Inserts or replaces a draft.
    public func saveDraft(_ draft: Draft) async throws {
        try await write { try $0.saveDraft(draft) }
    }

    /// Removes a draft.
    public func removeDraft(_ id: DraftID) async throws {
        try await write { try $0.removeDraft(id) }
    }

    /// Outbox ops that should be sent now, in outbox order.
    public func sendableOps(limit: Int? = nil) async throws -> [PendingOp] {
        try await pendingOps(.sendable, limit: limit)
    }

    /// ``completedTodaySnapshot(now:calendar:dayStartMinutes:)`` for a day that begins at
    /// midnight.
    public func completedTodaySnapshot(now: Date, calendar: Calendar) async throws -> [TaskItem] {
        try await completedTodaySnapshot(now: now, calendar: calendar, dayStartMinutes: 0)
    }

    /// ``observeCompletedToday(calendar:dayStartMinutes:now:)`` for a day that begins at
    /// midnight.
    public func observeCompletedToday(
        calendar: Calendar, now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskItem]> {
        observeCompletedToday(calendar: calendar, dayStartMinutes: 0, now: now)
    }
}
