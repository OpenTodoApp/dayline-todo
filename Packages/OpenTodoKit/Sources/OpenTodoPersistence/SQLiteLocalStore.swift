import Foundation
import GRDB
import OpenTodoModel
import Synchronization

/// The ``LocalStore`` on disk: SQLite through GRDB (see the module notes in
/// OpenTodoPersistence.swift for why GRDB).
///
/// - An ordinary file database uses a `DatabasePool` (WAL): the UI reads while the sync engine
///   writes. Writes are serialized by GRDB and each ``write(_:)`` is one SQLite
///   transaction, so a crash at any point leaves either all or none of it.
/// - The schema is migrated to the latest version when the store is opened
///   (``SQLiteSchema``). The device ID is created by the first migration and kept for
///   the database's lifetime.
/// - A database that cannot be used throws `DatabaseUnavailable` (issue #28) and is left
///   as it is: a file that does not open, a migration that fails (it is rolled back) and
///   a schema written by a newer version of the app (no migration runs and no table is
///   written). An encrypted account uses a SQLCipher queue. Only a verified upgrade
///   replaces an existing file.
/// - Observable queries use GRDB's `ValueObservation`: the query runs again after
///   every committed transaction that touches its tables, and unchanged results are
///   not yielded twice. The task lists, the open counts and the outbox summary run on a
///   reader connection of the pool, so a write does not wait for them; the queries that
///   keep a cache on the writer connection run there (``QueryTracking``).
///   A query that fails is started again with a growing delay, and a
///   task that cannot be decoded is left out of the lists (``QueryObservation``); both are
///   reported by ``observeDataHealth()``.
/// - Snapshot reads and transactions are strict: they throw for a value that cannot be
///   decoded, so no write and no sync exchange is worked out from part of the data.
/// - Search uses an FTS5 index over task titles and notes (`unicode61`, diacritics
///   removed), as prefix queries.
public final class SQLiteLocalStore: LocalStore {
    typealias FaultInjector = @Sendable (WriteStep) throws -> Void
    /// For tests: called before every observed query; a thrown error is the query's.
    typealias ReadFaultInjector = @Sendable () throws -> Void

    private let writer: any DatabaseWriter
    private let checkWriter: (@Sendable (Database) throws -> Void)?
    private let faultInjector: FaultInjector?
    private let reminderCache: ReminderSnapshotCache
    private let completedCounter: CompletedTaskCounter
    private let subtaskRows: SubtaskRowsCache
    private let reminderObservation: AnyDatabaseCancellable
    private let sectionSignal: CommitSignal
    private let sectionObservation: AnyDatabaseCancellable
    private let outboxSignal: CommitSignal
    private let outboxObservation: AnyDatabaseCancellable
    private let readFaultInjector: ReadFaultInjector?
    private let retryDelay: @Sendable (Int) -> Duration
    private let health = ReadHealthMonitor()
    private let reminderHealthID = UUID()
    /// Whether a query or the outbox was ever observed, and so may have a read queued.
    private let hasObserved = Atomic(false)
    private let observationQueue = DispatchQueue(label: "OpenTodoPersistence.SQLiteLocalStore.observation")

    /// Opens the database at `fileURL`, creating it if needed, and migrates it.
    /// The parent directory must exist.
    public convenience init(fileURL: URL) throws {
        try self.init(fileURL: fileURL, faultInjector: nil)
    }

    /// End access to an ordinary database before converting it. Even if a view retains
    /// the old repository, no reader may hold its WAL open across replacement.
    package func closeForUpgrade() throws {
        reminderObservation.cancel()
        sectionObservation.cancel()
        outboxObservation.cancel()
        // A commit queues reads for connections of the pool (``QueryTracking/fixed(_:)``), and
        // one still queued when the pool closes would open the file again. So no commit may
        // queue another, and the queued ones go first: those of a commit in progress, then
        // the pool's queue, which is served in order.
        health.endQueries()
        if hasObserved.load(ordering: .sequentiallyConsistent) {
            writer.writeWithoutTransaction { _ in }
            let served = DispatchSemaphore(value: 0)
            writer.asyncRead { _ in served.signal() }
            served.wait()
        }
        try writer.close()
    }

    /// A store in a private in-memory SQLite database (tests, previews).
    public static func inMemory() throws -> SQLiteLocalStore {
        try SQLiteLocalStore(writer: DatabaseQueue(configuration: configuration()), faultInjector: nil)
    }

    /// For tests: `faultInjector` is called at every ``WriteStep`` and may throw to
    /// simulate a crash at that point.
    convenience init(fileURL: URL, faultInjector: FaultInjector?, restricted: Bool = false) throws {
        let pool: DatabasePool
        do {
            var configuration = Self.configuration(restricted: restricted)
            // A fast switch back can overlap the last connection's WAL cleanup or a
            // finishing write. Give the pool writer a bounded wait, including during
            // setup and account binding. GRDB handles the pool readers separately.
            configuration.busyMode = .timeout(0.5)
            pool = try DatabasePool(path: fileURL.path, configuration: configuration)
        } catch {
            // The file is kept as it is; the underlying failure names a path and is not passed on.
            throw DatabaseUnavailable(.openFailed)
        }
        try self.init(writer: pool, faultInjector: faultInjector)
    }

    /// For tests: an in-memory database with a fault injector.
    static func inMemory(faultInjector: FaultInjector?) throws -> SQLiteLocalStore {
        try SQLiteLocalStore(writer: DatabaseQueue(configuration: configuration()), faultInjector: faultInjector)
    }

    init(
        writer: any DatabaseWriter, faultInjector: FaultInjector?, readFaultInjector: ReadFaultInjector? = nil,
        checkWriter: (@Sendable (Database) throws -> Void)? = nil,
        retryDelay: @escaping @Sendable (Int) -> Duration = { SQLiteLocalStore.retryDelay(afterFailures: $0) }
    ) throws {
        self.writer = writer
        self.checkWriter = checkWriter
        self.faultInjector = faultInjector
        self.readFaultInjector = readFaultInjector
        self.retryDelay = retryDelay
        try Self.migrate(writer)
        do {
            completedCounter = try CompletedTaskCounter(installingOn: writer)
            // Before any observation: its triggers' names are moved to the stale ones before
            // an observation reads after a commit (observers are told in the order added).
            subtaskRows = try SubtaskRowsCache(installingOn: writer)
        } catch {
            throw DatabaseUnavailable(.openFailed)
        }
        let cache = ReminderSnapshotCache()
        reminderCache = cache
        // The callback and snapshot read both run on the writer queue, so no projection
        // can be cached across an intervening commit. Checkpoint and outbox-only writes
        // do not touch these tables. Rollbacks do not notify.
        reminderObservation = DatabaseRegionObservation(tracking: [
            Table("reminders"), Table("tasks"), Table("projects"), Table("places"),
        ]).start(in: writer, onError: { _ in }, onChange: { _ in cache.invalidate() })
        let sections = CommitSignal()
        sectionSignal = sections
        sectionObservation = DatabaseRegionObservation(tracking: Table("sections"))
            .start(in: writer, onError: { _ in }, onChange: { _ in sections.send() })
        let signal = CommitSignal()
        outboxSignal = signal
        // Every column of an op but `attempts`: handing an op to the network changes no value.
        // An exchange may change none of the ops, but always the last sync time.
        outboxObservation = DatabaseRegionObservation(tracking: [
            Table("pending_ops").select(
                Column("id"), Column("command_id"), Column("entity"), Column("entity_id"), Column("field"),
                Column("value"), Column("ts"), Column("device"), Column("status"), Column("status_detail"),
                Column("sequence"), Column("created_at")),
            Table("sync_state").select(Column("last_synced_at")),
        ]).start(in: writer, onError: { _ in }, onChange: { _ in signal.send() })
        health.add(reminderHealthID) {}
    }

    /// The wait before an observed query runs again after its `failures`-th failure in a
    /// row: half a second, doubled each time, at most 30 seconds.
    static func retryDelay(afterFailures failures: Int) -> Duration {
        .milliseconds(min(500 << min(max(failures, 1) - 1, 6), 30_000))
    }

    /// For an account-bound store only. The caller has already checked and protected
    /// the account directory. This limits residual data, it does not encrypt the file.
    package convenience init(restrictedFileURL: URL) throws {
        try self.init(fileURL: restrictedFileURL, faultInjector: nil, restricted: true)
    }

    static func configuration(restricted: Bool = false, initial: Configuration = Configuration()) -> Configuration {
        var configuration = initial
        configuration.label = "OpenTodoLocalStore"
        if restricted {
            configuration.prepareDatabase { db in
                // Apply on every reader too, before any temporary table exists.
                try db.execute(sql: "PRAGMA temp_store = MEMORY")
                guard try Int.fetchOne(db, sql: "PRAGMA temp_store") == 2 else {
                    throw DatabaseUnavailable(.openFailed)
                }
                guard !db.configuration.readonly else { return }
                // Overwrite deleted table cells and shrink a reusable WAL on reset.
                // Neither guarantees removal from FTS segments or an active WAL.
                guard try Int.fetchOne(db, sql: "PRAGMA secure_delete = ON") == 1,
                    try Int.fetchOne(db, sql: "PRAGMA journal_size_limit = 0") == 0
                else { throw DatabaseUnavailable(.openFailed) }
            }
        }
        return configuration
    }

    /// Brings the database to this version's schema, or throws `DatabaseUnavailable` and
    /// leaves the database as it is (issue #28):
    /// - the applied migrations cannot be read: ``DatabaseProblem/openFailed``;
    /// - the database names a migration this version does not know, so a newer version
    ///   wrote it: ``DatabaseProblem/newerSchema``, checked before any migration runs
    ///   (GRDB itself would ignore the unknown names and go on). A newer migration that only
    ///   adds indexes (``SQLiteSchema/indexOnlySuffix``) is no reason: this version reads
    ///   and writes the database as before, and SQLite keeps the index (audit A-6);
    /// - a migration fails: ``DatabaseProblem/migrationFailed``. Each migration runs in its
    ///   own transaction, so the failed one is rolled back and the earlier ones stay. The
    ///   unsent changes are then counted in the outbox, which every schema since `v1` has,
    ///   unless projects are kept aside (``unsentChangeCount(in:)``).
    static func migrate(_ writer: any DatabaseWriter) throws {
        let migrator = SQLiteSchema.migrator(deviceID: { SyncCheckpoint.makeDeviceID() })
        let isNewer: Bool
        do {
            isNewer = try writer.read { db in try SQLiteSchema.isSuperseded(db, by: migrator) }
        } catch {
            throw DatabaseUnavailable(.openFailed)
        }
        guard !isNewer else { throw DatabaseUnavailable(.newerSchema) }
        do {
            try migrator.migrate(writer)
        } catch {
            throw DatabaseUnavailable(.migrationFailed, unsentChangeCount: unsentChangeCount(in: writer))
        }
    }

    /// The start of the `sync_meta` keys under which the sync engine keeps whole projects aside,
    /// with their unsent changes (`WithheldProjects.keyPrefix` in OpenTodoSync, issue #81).
    package static let withheldProjectKeyPrefix = "withheld_project."

    /// The outbox's changes, each counted once: ops of one command together, an op without
    /// a command on its own, whatever their status (as `LiveRepository.unsentChangeCount()`
    /// counts them). `nil` when the outbox cannot be read, and when projects are kept aside:
    /// they may exist only here, and what they hold is the sync engine's to read. A number
    /// without them would say that less is lost than there is.
    private static func unsentChangeCount(in writer: any DatabaseWriter) -> Int? {
        try? writer.read { db -> Int? in
            // The table is there since `v3`; a database that failed before it keeps nothing aside.
            if try db.tableExists("sync_meta"),
                try Bool.fetchOne(
                    db, sql: "SELECT EXISTS (SELECT 1 FROM sync_meta WHERE key GLOB ? || '*')",
                    arguments: [withheldProjectKeyPrefix]) == true
            {
                return nil
            }
            return try Int.fetchOne(
                db, sql: "SELECT COUNT(DISTINCT COALESCE('c:' || command_id, 'o:' || id)) FROM pending_ops")
        }
    }

    /// The identifiers of the migrations applied to this database, in order.
    public func appliedMigrations() async throws -> [String] {
        try await writer.read { db in
            try SQLiteSchema.migrator(deviceID: { "" }).appliedMigrations(db)
        }
    }

    /// The identifiers of every migration this version knows, in order.
    public static var knownMigrations: [String] { SQLiteSchema.migrationIdentifiers }

    /// Record the verified identity on a normal open. A later combined list can then check
    /// the inactive file without opening a second session or writing any metadata itself.
    package func bindOrdinaryUser(_ user: String) throws {
        guard !user.isEmpty else { throw DatabaseUnavailable(.openFailed) }
        try writer.write { db in
            let tx = SQLiteTransaction(db: db, faultInjector: nil, sealed: false)
            guard try tx.syncMetadata("requires_encrypted_sync") == nil,
                try tx.syncMetadata("open_encrypted_registers") == nil
            else { throw DatabaseUnavailable(.openFailed) }
            let expected = Data(user.utf8)
            if let stored = try tx.syncMetadata("account_user_id") {
                guard stored == expected else { throw DatabaseUnavailable(.openFailed) }
            } else {
                try tx.setSyncMetadata(expected, for: "account_user_id")
            }
        }
    }

    // MARK: - Transactions

    public func write<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R {
        let faultInjector = faultInjector
        return try await writer.write { db in
            try self.checkWriter?(db)
            return try body(
                SQLiteTransaction(db: db, faultInjector: faultInjector, sealed: self.checkWriter != nil))
        }
    }

    public func read<R: Sendable>(_ body: @Sendable (any LocalStoreTransaction) throws -> R) async throws -> R {
        // GRDB's read access is a deferred transaction on a read-only connection.
        try await writer.read { db in try body(SQLiteTransaction(db: db, faultInjector: nil)) }
    }

    // MARK: - Snapshot reads

    public func task(_ id: TaskID) async throws -> TaskItem? {
        try await writer.read { db in try SQLiteQueries.task(db, id: id) }
    }

    public func todaySnapshot(now: Date, calendar: Calendar) async throws -> TodayBuckets {
        try await writer.read { db in try SQLiteQueries.today(db, now: now, calendar: calendar) }
    }

    public func upcomingSnapshot(now: Date, calendar: Calendar) async throws -> [UpcomingDay] {
        try await writer.read { db in try SQLiteQueries.upcoming(db, now: now, calendar: calendar) }
    }

    public func openTaskCountsSnapshot(now: Date, calendar: Calendar) async throws -> OpenTaskCounts {
        let counter = completedCounter
        return try await writer.read { db in
            var counts = try SQLiteQueries.openTaskCounts(db, now: now, calendar: calendar)
            counts.completedProjects = try SQLiteQueries.completedTaskCounts(db, counter: counter)
            return counts
        }
    }

    public func inboxSnapshot() async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.inbox(db) }
    }

    public func plannedSnapshot() async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.planned(db) }
    }

    public func assignedSnapshot(to user: UserID) async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.assigned(db, to: user) }
    }

    public func projectsSnapshot() async throws -> [Project] {
        try await writer.read { db in try SQLiteQueries.visibleProjects(db) }
    }

    public func projectSnapshot(_ id: ProjectID) async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.projectTasks(db, id: id) }
    }

    public func searchSnapshot(_ text: String) async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.search(db, text: text) }
    }

    public func sectionsSnapshot(_ projectID: ProjectID) async throws -> [ProjectSection] {
        try await writer.read { db in try SQLiteQueries.sections(db, projectID: projectID) }
    }

    public func groupedProjectSnapshot(_ projectID: ProjectID) async throws -> [SectionGroup] {
        try await writer.read { db in try SQLiteQueries.groupedProject(db, projectID: projectID) }
    }

    public func labelsSnapshot() async throws -> [TaskLabel] {
        try await writer.read { db in try SQLiteQueries.visibleLabels(db) }
    }

    public func labelTasksSnapshot(_ id: LabelID) async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.labelTasks(db, labelID: id) }
    }

    public func placesSnapshot() async throws -> [Place] {
        try await writer.read { db in try SQLiteQueries.visiblePlaces(db) }
    }

    public func remindersSnapshot(of taskID: TaskID) async throws -> [Reminder] {
        try await writer.read { db in try SQLiteQueries.liveReminders(db, taskID: taskID) }
    }

    public var reminderRevision: UInt64 { reminderCache.revision }

    public func reminderChanges() -> AsyncStream<Void> { reminderCache.changes() }

    public func sectionChanges() -> AsyncStream<Void> {
        // As for ``outboxChanges()``: the listener reads.
        hasObserved.store(true, ordering: .sequentiallyConsistent)
        return sectionSignal.stream()
    }

    public func reminderSnapshot() async throws -> ReminderSnapshot {
        let (cache, health, healthID) = (reminderCache, health, reminderHealthID)
        return try await writer.writeWithoutTransaction { db in
            try cache.snapshot {
                var snapshot = ReminderSnapshot()
                let unreadable = UnreadableTasks()
                try db.inSavepoint {
                    snapshot = try SQLiteQueries.reminderSnapshot(db, unreadable: unreadable)
                    return .commit
                }
                health.update(healthID, unreadable: unreadable.ids, isFailing: false)
                return snapshot
            }
        }
    }

    public func commentsSnapshot(of taskID: TaskID) async throws -> [TaskComment] {
        try await writer.read { db in try SQLiteQueries.comments(db, taskID: taskID) }
    }

    public func visibleTaskSnapshot(_ id: TaskID) async throws -> TaskItem? {
        try await writer.read { db in try SQLiteQueries.visibleTask(db, id: id) }
    }

    public func subtasksSnapshot(of taskID: TaskID) async throws -> [TaskItem] {
        try await writer.read { db in try SQLiteQueries.subtasks(db, parentID: taskID) }
    }

    public func pendingOps(_ filter: PendingOpFilter, limit: Int?) async throws -> [PendingOp] {
        try await writer.read { db in try SQLiteQueries.pendingOps(db, filter: filter, limit: limit) }
    }

    public func outboxSummary() async throws -> OutboxSummary {
        try await writer.read { db in try SQLiteQueries.outboxSummary(db) }
    }

    public func syncCheckpoint() async throws -> SyncCheckpoint {
        try await writer.read { db in try SQLiteQueries.syncCheckpoint(db) }
    }

    public func fieldRegisters() async throws -> [FieldRegister] {
        try await writer.read { db in try SQLiteQueries.fieldRegisters(db) }
    }

    public func drafts() async throws -> [Draft] {
        try await writer.read { db in try SQLiteQueries.drafts(db) }
    }

    public func completedTodaySnapshot(now: Date, calendar: Calendar, dayStartMinutes: Int) async throws -> [TaskItem] {
        try await writer.read { db in
            try SQLiteQueries.completedToday(db, now: now, calendar: calendar, dayStartMinutes: dayStartMinutes)
        }
    }

    public func completedSnapshot(_ scope: CompletedScope, limit: Int) async throws -> CompletedPage {
        let counter = completedCounter
        return try await writer.read { db in
            try SQLiteQueries.completed(db, scope: scope, limit: limit, counter: counter)
        }
    }

    public func commandRecord(_ id: CommandID) async throws -> CommandRecord {
        try await writer.read { db in try SQLiteQueries.commandRecord(db, id: id) }
    }

    // MARK: - Observable queries

    public func observeSpotlightTasks(
        calendar: Calendar, now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskSummary]> {
        observe(.taskFacts) { db, unreadable in try SQLiteQueries.spotlightTasks(db, now: now(), calendar: calendar, unreadable: unreadable) }
    }

    public func observeTodayRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<TodayBuckets> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.today(db, now: now(), calendar: calendar, includeDetails: false, unreadable: unreadable) }
    }

    public func observeUpcomingRows(calendar: Calendar, now: @escaping @Sendable () -> Date) -> AsyncStream<[UpcomingDay]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.upcoming(db, now: now(), calendar: calendar, includeDetails: false, unreadable: unreadable) }
    }

    public func observeInboxRows() -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in
            try SQLiteQueries.inbox(db, includeDetails: false, unreadable: unreadable)
        }
    }

    public func observePlannedRows() -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in
            try SQLiteQueries.planned(db, includeDetails: false, unreadable: unreadable)
        }
    }

    public func observeAssignedRows(to user: UserID) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in
            try SQLiteQueries.assigned(db, to: user, includeDetails: false, unreadable: unreadable)
        }
    }

    public func observeLabelRows(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        observe(.labelTasks) { db, unreadable in
            try SQLiteQueries.labelTasks(db, labelID: id, includeDetails: false, unreadable: unreadable)
        }
    }

    public func observeProjectRows(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.projectTasks(db, id: id, includeDetails: false, unreadable: unreadable) }
    }

    public func observeGroupedProjectRows(_ id: ProjectID) -> AsyncStream<[SectionGroup]> {
        observe(.groupedProject) { db, unreadable in try SQLiteQueries.groupedProject(db, projectID: id, includeDetails: false, unreadable: unreadable) }
    }

    public func observeSearchRows(_ text: String) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.search(db, text: text, includeDetails: false, unreadable: unreadable) }
    }

    public func observeToday(
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<TodayBuckets> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.today(db, now: now(), calendar: calendar, unreadable: unreadable) }
    }

    public func observeUpcoming(
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[UpcomingDay]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.upcoming(db, now: now(), calendar: calendar, unreadable: unreadable) }
    }

    public func observeOpenTaskCounts(
        calendar: Calendar,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<OpenTaskCounts> {
        observe(.taskFacts) { db, unreadable in try SQLiteQueries.openTaskCounts(db, now: now(), calendar: calendar, unreadable: unreadable) }
    }

    public func observeCompletedTaskCounts() -> AsyncStream<[ProjectID: Int]> {
        let counter = completedCounter
        return observe { db, _ in try SQLiteQueries.completedTaskCounts(db, counter: counter) }
    }

    public func observeInbox() -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.inbox(db, unreadable: unreadable) }
    }

    public func observePlanned() -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.planned(db, unreadable: unreadable) }
    }

    public func observeAssigned(to user: UserID) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.assigned(db, to: user, unreadable: unreadable) }
    }

    public func observeProjects() -> AsyncStream<[Project]> {
        observe { db, _ in try SQLiteQueries.visibleProjects(db) }
    }

    public func observeProject(_ id: ProjectID) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.projectTasks(db, id: id, unreadable: unreadable) }
    }

    public func observeSearch(_ text: String) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.search(db, text: text, unreadable: unreadable) }
    }

    public func observeSections(_ projectID: ProjectID) -> AsyncStream<[ProjectSection]> {
        observe { db, _ in try SQLiteQueries.sections(db, projectID: projectID) }
    }

    public func observeGroupedProject(_ projectID: ProjectID) -> AsyncStream<[SectionGroup]> {
        observe(.groupedProject) { db, unreadable in try SQLiteQueries.groupedProject(db, projectID: projectID, unreadable: unreadable) }
    }

    public func observeLabels() -> AsyncStream<[TaskLabel]> {
        observe { db, _ in try SQLiteQueries.visibleLabels(db) }
    }

    public func observeLabelCounts() -> AsyncStream<[LabelID: Int]> {
        observe(.labelCounts) { db, unreadable in try SQLiteQueries.labelCounts(db, unreadable: unreadable) }
    }

    public func observeLabelTasks(_ id: LabelID) -> AsyncStream<[TaskItem]> {
        observe(.labelTasks) { db, unreadable in try SQLiteQueries.labelTasks(db, labelID: id, unreadable: unreadable) }
    }

    public func observePlaces() -> AsyncStream<[Place]> {
        observe { db, _ in try SQLiteQueries.visiblePlaces(db) }
    }

    public func observeReminders(of taskID: TaskID) -> AsyncStream<[Reminder]> {
        observe { db, _ in try SQLiteQueries.liveReminders(db, taskID: taskID) }
    }

    public func observeComments(of taskID: TaskID) -> AsyncStream<[TaskComment]> {
        observe { db, _ in try SQLiteQueries.comments(db, taskID: taskID) }
    }

    /// After a commit, reads only the children of the parents it touched (audit R6,
    /// ``SubtaskRowsCache``).
    public func observeSubtaskRows() -> AsyncStream<[TaskItem]> {
        let rows = subtaskRows
        rows.retain()
        let stream = observe(
            ended: { rows.release() },
            { db, unreadable in try rows.rows(db, unreadable: unreadable) })
        rows.prepare(in: writer)
        return stream
    }

    public func observeSubtasks(of taskID: TaskID) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in try SQLiteQueries.subtasks(db, parentID: taskID, unreadable: unreadable) }
    }

    public func observeSubtaskChecklist(of taskID: TaskID) -> AsyncStream<[SubtaskChecklist.Row]> {
        observe(.taskList) { db, unreadable in
            try SQLiteQueries.subtaskChecklist(db, of: taskID, unreadable: unreadable)
        }
    }

    public func observeVisibleTask(_ id: TaskID) -> AsyncStream<TaskItem?> {
        // An unreadable task is not a deleted one (`nil`): nothing is yielded for it.
        observe(.taskList) { db, unreadable in
            do {
                return try SQLiteQueries.visibleTask(db, id: id)
            } catch let LocalStoreError.corruptValue(value) {
                unreadable.ids.insert(id.rawValue)
                throw LocalStoreError.corruptValue(value)
            }
        }
    }

    /// One snapshot for an ordinary workspace list. Like currentTask, this read
    /// does not register a transient observer or change the list's health count.
    /// A cancelled consumer can leave even when the writer is still queued.
    package func visibleAncestorsSnapshot(from ids: Set<TaskID>) -> AsyncStream<[TaskID: TaskItem?]> {
        snapshot { db in try SQLiteQueries.visibleAncestors(db, from: ids, unreadable: UnreadableTasks()) }
    }

    /// The first value of ``observeGroupedProjectRows(_:)`` of each of `ids`, all as of one moment and
    /// read with the same few queries however many there are. Like ``visibleAncestorsSnapshot(from:)`` it
    /// observes nothing and ends without a value when the read fails. A task that cannot be decoded is
    /// left out, as in the lists, which count it in the store's health.
    package func groupedProjectRowsSnapshot(of ids: Set<ProjectID>) -> AsyncStream<[ProjectID: [SectionGroup]]> {
        snapshot { db in
            try SQLiteQueries.groupedProjects(db, ids: ids, includeDetails: false, unreadable: UnreadableTasks())
        }
    }

    /// The result of `fetch` once; nothing when it fails.
    private func snapshot<Value: Sendable>(
        _ fetch: @escaping @Sendable (Database) throws -> Value
    ) -> AsyncStream<Value> {
        AsyncStream { continuation in
            let read = Task { [writer] in
                defer { continuation.finish() }
                let result = try? await writer.read(fetch)
                if let result, !Task.isCancelled { continuation.yield(result) }
            }
            continuation.onTermination = { _ in read.cancel() }
        }
    }

    /// The tasks with `ids` and all their ancestors as one observation: a commit reads each
    /// level once, however many tasks there are. The value has `nil` for a task that does not
    /// exist or is hidden, and no entry for one that cannot be read.
    package func observeVisibleAncestors(from ids: Set<TaskID>) -> AsyncStream<[TaskID: TaskItem?]> {
        observe(.taskList) { db, unreadable in
            try SQLiteQueries.visibleAncestors(db, from: ids, unreadable: unreadable)
        }
    }

    /// Only open document notes need this query. Include local discards made by other windows.
    package func observeRecoveredNote(for taskID: TaskID) -> AsyncStream<RecoveredNote?> {
        observe { db, _ in
            try SQLiteTransaction(db: db, faultInjector: nil).recoveredNote(for: taskID)
        }
    }

    public func observeOutbox() -> AsyncStream<OutboxSummary> {
        observe(.outbox) { db, _ in try SQLiteQueries.outboxSummary(db) }
    }

    /// Signals every commit from now on that changed an op or stored an exchange, also when
    /// ``observeOutbox()`` has nothing new to send because the counts stay equal. For readers
    /// of something else than the counts: nothing is counted for them (issue #61).
    ///
    /// The stream sends nothing at first, and stays open without signals once the database
    /// is closed. A read that starts after a signal sees its commit.
    package func outboxChanges() -> AsyncStream<Void> {
        // The listener reads, so a read can be queued when the database closes.
        hasObserved.store(true, ordering: .sequentiallyConsistent)
        return outboxSignal.stream()
    }

    public func observeCompletedToday(
        calendar: Calendar,
        dayStartMinutes: Int,
        now: @escaping @Sendable () -> Date
    ) -> AsyncStream<[TaskItem]> {
        observe(.taskList) { db, unreadable in
            try SQLiteQueries.completedToday(db, now: now(), calendar: calendar, dayStartMinutes: dayStartMinutes, unreadable: unreadable)
        }
    }

    public func observeCompleted(_ scope: CompletedScope, limit: Int) -> AsyncStream<CompletedPage> {
        let counter = completedCounter
        return observe { db, unreadable in
            try SQLiteQueries.completed(db, scope: scope, limit: limit, counter: counter, unreadable: unreadable)
        }
    }

    public func observeCommandRecord(_ id: CommandID) -> AsyncStream<CommandRecord> {
        observe { db, _ in try SQLiteQueries.commandRecord(db, id: id) }
    }

    public func observeDataHealth() -> AsyncStream<LocalDataHealth> { health.stream() }

    public func retryFailedReads() {
        health.retry()
        // Those who read after a signal report no failure here, so all of them read again.
        outboxSignal.send()
    }

    /// Runs `fetch` now and after every relevant commit, and again after a failure
    /// (``QueryObservation``). Ends only when the stream is dropped.
    /// - Parameters:
    ///   - tracking: ``QueryTracking/writer``, unless every table `fetch` can read is named.
    ///   - ended: Called once when the stream is dropped.
    private func observe<Value: Sendable & Equatable>(
        _ tracking: QueryTracking = .writer,
        ended: (@Sendable () -> Void)? = nil,
        _ fetch: @escaping @Sendable (Database, UnreadableTasks) throws -> Value
    ) -> AsyncStream<Value> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Value.self,
            bufferingPolicy: .bufferingNewest(1)
        )
        hasObserved.store(true, ordering: .sequentiallyConsistent)
        let fault = readFaultInjector
        let observation = QueryObservation(
            writer: writer, queue: observationQueue, health: health, retryDelay: retryDelay,
            tracking: tracking, continuation: continuation,
            fetch: { db, unreadable in
                try fault?()
                return try fetch(db, unreadable)
            })
        continuation.onTermination = { _ in
            observation.end()
            ended?()
        }
        observation.start()
        return stream
    }
}

// MARK: - Transaction

/// A ``LocalStoreTransaction`` over one GRDB write transaction.
final class SQLiteTransaction: LocalStoreTransaction, SendableOutboxPaging {
    private let db: Database
    private let faultInjector: SQLiteLocalStore.FaultInjector?
    private let sealed: Bool

    init(db: Database, faultInjector: SQLiteLocalStore.FaultInjector?, sealed: Bool = false) {
        self.db = db
        self.faultInjector = faultInjector
        self.sealed = sealed
    }

    func task(_ id: TaskID) throws -> TaskItem? { try SQLiteQueries.task(db, id: id) }

    func project(_ id: ProjectID) throws -> Project? {
        try Row.fetchOne(db, sql: "SELECT * FROM projects WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodeProject)
    }

    func projectDeletedAt(_ id: ProjectID) throws -> Date? {
        try Int64?.fetchOne(db, sql: "SELECT deleted_at FROM projects WHERE id = ?", arguments: [id.rawValue])
            .flatMap { $0 }
            .map(Date.init(unixMilliseconds:))
    }

    func liveProjects() throws -> [Project] {
        try Row.fetchAll(db, sql: "SELECT * FROM projects WHERE deleted_at IS NULL").map(SQLiteQueries.decodeProject)
    }

    func projectsWithDeletionDates() throws -> [(project: Project, deletedAt: Date?)] {
        try Row.fetchAll(db, sql: "SELECT * FROM projects").map { row in
            let timestamp: Int64? = row["deleted_at"]
            return (SQLiteQueries.decodeProject(row), timestamp.map(Date.init(unixMilliseconds:)))
        }
    }

    func trashTasks(includingLiveChildren: Bool) throws -> [TaskItem] {
        try SQLiteQueries.trashTasks(db, includingLiveChildren: includingLiveChildren)
    }

    func listedTrashTasks() throws -> [TaskItem] {
        try SQLiteQueries.trashTasks(db, includingLiveChildren: false, unreadable: UnreadableTasks())
    }

    func tasks(inSection id: SectionID) throws -> [TaskItem] {
        try SQLiteQueries.tasks(inSection: id, db)
    }

    func tasks(carryingLabel id: LabelID) throws -> [TaskItem] {
        try SQLiteQueries.tasks(carryingLabel: id, db)
    }

    func section(_ id: SectionID) throws -> ProjectSection? {
        try Row.fetchOne(db, sql: "SELECT * FROM sections WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodeSection)
    }

    func allSections() throws -> [ProjectSection] {
        try Row.fetchAll(db, sql: "SELECT * FROM sections").map(SQLiteQueries.decodeSection)
    }

    func label(_ id: LabelID) throws -> TaskLabel? {
        try Row.fetchOne(db, sql: "SELECT * FROM labels WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodeLabel)
    }

    func allLabels() throws -> [TaskLabel] {
        try Row.fetchAll(db, sql: "SELECT * FROM labels").map(SQLiteQueries.decodeLabel)
    }

    func place(_ id: PlaceID) throws -> Place? {
        try Row.fetchOne(db, sql: "SELECT * FROM places WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodePlace)
    }

    func allPlaces() throws -> [Place] {
        try Row.fetchAll(db, sql: "SELECT * FROM places").map(SQLiteQueries.decodePlace)
    }

    func reminder(_ id: ReminderID) throws -> Reminder? {
        try Row.fetchOne(db, sql: "SELECT * FROM reminders WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodeReminder)
    }

    func reminders(ofTask taskID: TaskID) throws -> [Reminder] {
        try SQLiteQueries.reminders(db, taskID: taskID)
    }

    func liveReminders() throws -> [Reminder] { try SQLiteQueries.liveReminders(db) }

    func comment(_ id: CommentID) throws -> TaskComment? {
        try Row.fetchOne(db, sql: "SELECT * FROM comments WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodeComment)
    }

    func comments(ofTask taskID: TaskID) throws -> [TaskComment] {
        try SQLiteQueries.comments(db, taskID: taskID)
    }

    func taskAuthor(_ id: TaskID) throws -> String? {
        try String.fetchOne(db, sql: "SELECT account_id FROM task_authors WHERE task_id = ?", arguments: [id.rawValue])
    }

    func pendingOp(_ id: OpID) throws -> PendingOp? {
        try Row.fetchOne(db, sql: "SELECT * FROM pending_ops WHERE id = ?", arguments: [id.rawValue])
            .map(SQLiteQueries.decodePendingOp)
    }

    func pendingOps(_ filter: PendingOpFilter, limit: Int?) throws -> [PendingOp] {
        try SQLiteQueries.pendingOps(db, filter: filter, limit: limit)
    }

    func sendableEntities(prefixLimit: Int) throws -> [EntityRef] {
        let statement = try db.cachedStatement(sql: """
            SELECT entity, entity_id FROM pending_ops WHERE status = 'pending' ORDER BY sequence LIMIT ?
            """)
        var seen = Set<EntityRef>()
        var entities: [EntityRef] = []
        let rows = try Row.fetchCursor(statement, arguments: [prefixLimit])
        while let row = try rows.next() {
            let entity = EntityRef(kind: EntityKind(rawValue: row["entity"]), id: row["entity_id"])
            if seen.insert(entity).inserted { entities.append(entity) }
        }
        return entities
    }

    func visitSendableOps(of entity: EntityRef, _ visit: (PendingOp) -> Bool) throws {
        let statement = try db.cachedStatement(sql: """
            SELECT * FROM pending_ops
            WHERE status = 'pending' AND entity = ? AND entity_id = ? ORDER BY sequence
            """)
        let rows = try Row.fetchCursor(statement, arguments: [entity.kind.rawValue, entity.id])
        while let row = try rows.next() {
            let op = try SQLiteQueries.decodePendingOp(row)
            if !visit(op) { return }
        }
    }

    func fieldRegister(_ entity: EntityRef, field: String) throws -> FieldRegister? {
        try Row.fetchOne(
            db,
            sql: "SELECT * FROM field_registers WHERE entity = ? AND entity_id = ? AND field = ?",
            arguments: [entity.kind.rawValue, entity.id, field]
        ).map(SQLiteQueries.decodeRegister)
    }

    func fieldRegisters() throws -> [FieldRegister] { try SQLiteQueries.fieldRegisters(db) }

    func fieldRegisters(of entity: EntityRef) throws -> [FieldRegister] {
        try Row.fetchAll(
            db,
            sql: "SELECT * FROM field_registers WHERE entity = ? AND entity_id = ? ORDER BY field",
            arguments: [entity.kind.rawValue, entity.id]
        ).map(SQLiteQueries.decodeRegister)
    }

    func fieldRegisters(kind: EntityKind, field: String) throws -> [FieldRegister] {
        // A store that has never been analyzed can otherwise pick the primary key,
        // which reads the entire kind to find one field.
        try Row.fetchAll(
            db,
            sql: """
                SELECT * FROM field_registers INDEXED BY field_registers_by_kind_field
                WHERE entity = ? AND field = ? ORDER BY entity_id
                """,
            arguments: [kind.rawValue, field]
        ).map(SQLiteQueries.decodeRegister)
    }

    func syncCheckpoint() throws -> SyncCheckpoint { try SQLiteQueries.syncCheckpoint(db) }

    func syncMetadata(_ key: String) throws -> Data? {
        try Data.fetchOne(db, sql: "SELECT value FROM sync_meta WHERE key = ?", arguments: [key])
    }
    func drafts() throws -> [Draft] { try SQLiteQueries.drafts(db) }

    func upsertTask(_ task: TaskItem) throws {
        let labels = try String(decoding: JSONEncoder().encode(task.labelIDs.map(\.rawValue)), as: UTF8.self)
        // Any client can name a label twice, and the server keeps the list as sent. The triggers of
        // `task_label_membership` ignore the repeat, but not in the update of an upsert: SQLite aborts
        // there on every conflict, whatever a trigger says. After a plain update of the list, which
        // changes nothing for a new task, the upsert has no other list to write.
        if Set(task.labelIDs).count < task.labelIDs.count {
            try db.cachedStatement(sql: "UPDATE tasks SET label_ids = ? WHERE id = ?")
                .execute(arguments: [labels, task.id.rawValue])
        }
        // Prepared once per connection: preparing compiles every trigger on `tasks` again (the
        // search index, the completed counts and the subtask rows), which made up about a third
        // of a large first sync.
        try db.cachedStatement(
            sql: """
                INSERT INTO tasks (id, title, notes, due_date, due_time, due_tz, priority, label_ids,
                    completed_at, deleted_at, project_id, section_id, parent_id, created_at, position,
                    recurrence, series_id, occurrence_date, skipped, has_note_doc, deadline, start, evening,
                    location, day_part, sector, workspace_id, assignee_id, estimate_minutes)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    title = excluded.title, notes = excluded.notes, due_date = excluded.due_date,
                    due_time = excluded.due_time, due_tz = excluded.due_tz,
                    priority = excluded.priority, label_ids = excluded.label_ids,
                    completed_at = excluded.completed_at, deleted_at = excluded.deleted_at,
                    project_id = excluded.project_id, section_id = excluded.section_id,
                    parent_id = excluded.parent_id, created_at = excluded.created_at,
                    position = excluded.position, recurrence = excluded.recurrence,
                    series_id = excluded.series_id, occurrence_date = excluded.occurrence_date,
                    skipped = excluded.skipped, has_note_doc = excluded.has_note_doc,
                    deadline = excluded.deadline, start = excluded.start, evening = excluded.evening,
                    location = excluded.location, day_part = excluded.day_part, sector = excluded.sector,
                    workspace_id = excluded.workspace_id, assignee_id = excluded.assignee_id,
                    estimate_minutes = excluded.estimate_minutes
                """
        ).execute(
            arguments: [
                task.id.rawValue, task.title, task.notes,
                task.due?.date.description, task.due?.time?.description, task.due?.timeZoneIdentifier,
                task.priority, labels,
                task.completedAt?.unixMilliseconds, task.deletedAt?.unixMilliseconds,
                task.projectID?.rawValue, task.sectionID?.rawValue, task.parentID?.rawValue,
                task.createdAt.unixMilliseconds, task.position,
                task.serverFacts.recurrence, task.serverFacts.seriesID?.rawValue,
                task.serverFacts.occurrenceDate?.description, task.serverFacts.isSkipped,
                task.serverFacts.hasNoteDocument,
                task.deadline?.description, task.start?.wireValue, task.evening,
                task.location?.storageText, task.dayPart?.wireValue, task.sector?.wireValue,
                task.workspaceID?.rawValue, task.assigneeID?.rawValue, task.estimateMinutes,
            ]
        )
    }

    func upsertProject(_ project: Project) throws {
        try db.execute(
            sql: """
                INSERT INTO projects (id, name, position, parent_id, color, workspace_id, archived)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    name = excluded.name, position = excluded.position, parent_id = excluded.parent_id,
                    color = excluded.color, workspace_id = excluded.workspace_id, archived = excluded.archived
                """,
            arguments: [
                project.id.rawValue, project.name, project.position, project.parentID?.rawValue, project.color,
                project.workspaceID?.rawValue, project.isArchived,
            ]
        )
    }

    func setProjectDeletedAt(_ id: ProjectID, _ deletedAt: Date?) throws {
        try db.execute(
            sql: "UPDATE projects SET deleted_at = ? WHERE id = ?",
            arguments: [deletedAt?.unixMilliseconds, id.rawValue]
        )
    }

    func removeTask(_ id: TaskID) throws {
        try db.execute(sql: "DELETE FROM tasks WHERE id = ?", arguments: [id.rawValue])
    }

    func removeProject(_ id: ProjectID) throws {
        try db.execute(sql: "DELETE FROM projects WHERE id = ?", arguments: [id.rawValue])
    }

    func upsertSection(_ section: ProjectSection) throws {
        try db.execute(
            sql: """
                INSERT INTO sections (id, name, project_id, position, color, deleted_at) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    name = excluded.name, project_id = excluded.project_id, position = excluded.position,
                    color = excluded.color, deleted_at = excluded.deleted_at
                """,
            arguments: [
                section.id.rawValue, section.name, section.projectID.rawValue, section.position, section.color,
                section.deletedAt?.unixMilliseconds,
            ]
        )
    }

    func removeSection(_ id: SectionID) throws {
        try db.execute(sql: "DELETE FROM sections WHERE id = ?", arguments: [id.rawValue])
    }

    func upsertLabel(_ label: TaskLabel) throws {
        try db.execute(
            sql: """
                INSERT INTO labels (id, name, color, position, deleted_at, workspace_id) VALUES (?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    name = excluded.name, color = excluded.color, position = excluded.position,
                    deleted_at = excluded.deleted_at, workspace_id = excluded.workspace_id
                """,
            arguments: [
                label.id.rawValue, label.name, label.color, label.position, label.deletedAt?.unixMilliseconds,
                label.workspaceID?.rawValue,
            ]
        )
    }

    func removeLabel(_ id: LabelID) throws {
        try db.execute(sql: "DELETE FROM labels WHERE id = ?", arguments: [id.rawValue])
    }

    func upsertPlace(_ place: Place) throws {
        try db.execute(
            sql: """
                INSERT INTO places (id, name, address, geo, position, created_at, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    name = excluded.name, address = excluded.address, geo = excluded.geo,
                    position = excluded.position, created_at = excluded.created_at, deleted_at = excluded.deleted_at
                """,
            arguments: [
                place.id.rawValue, place.name, place.address, place.geo?.storageText, place.position,
                place.createdAt?.unixMilliseconds, place.deletedAt?.unixMilliseconds,
            ]
        )
    }

    func removePlace(_ id: PlaceID) throws {
        try db.execute(sql: "DELETE FROM places WHERE id = ?", arguments: [id.rawValue])
    }

    func upsertReminder(_ reminder: Reminder) throws {
        try db.execute(
            sql: """
                INSERT INTO reminders (id, task_id, kind, offset_minutes, fire_at, radius_m, delivered_at,
                    dismissed_at, created_at, deleted_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    task_id = excluded.task_id, kind = excluded.kind, offset_minutes = excluded.offset_minutes,
                    fire_at = excluded.fire_at, radius_m = excluded.radius_m, delivered_at = excluded.delivered_at,
                    dismissed_at = excluded.dismissed_at, created_at = excluded.created_at,
                    deleted_at = excluded.deleted_at
                """,
            arguments: [
                reminder.id.rawValue, reminder.taskID.rawValue, reminder.kind?.rawValue, reminder.offsetMinutes,
                reminder.fireAt?.unixMilliseconds, reminder.radiusMeters, reminder.deliveredAt?.unixMilliseconds,
                reminder.dismissedAt?.unixMilliseconds, reminder.createdAt?.unixMilliseconds,
                reminder.deletedAt?.unixMilliseconds,
            ]
        )
    }

    func removeReminder(_ id: ReminderID) throws {
        try db.execute(sql: "DELETE FROM reminders WHERE id = ?", arguments: [id.rawValue])
    }

    func upsertComment(_ comment: TaskComment) throws {
        try db.execute(
            sql: """
                INSERT INTO comments (id, task_id, author_id, parent_id, body, created_at, edited_at, deleted_at,
                    guest_name)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (id) DO UPDATE SET
                    task_id = excluded.task_id, author_id = excluded.author_id, parent_id = excluded.parent_id,
                    body = excluded.body, created_at = excluded.created_at, edited_at = excluded.edited_at,
                    deleted_at = excluded.deleted_at, guest_name = excluded.guest_name
                """,
            arguments: [
                comment.id.rawValue, comment.taskID.rawValue, comment.authorID, comment.parentID?.rawValue,
                comment.body, comment.createdAt?.unixMilliseconds, comment.editedAt?.unixMilliseconds,
                comment.deletedAt?.unixMilliseconds, comment.guestName,
            ]
        )
    }

    func removeComment(_ id: CommentID) throws {
        try db.execute(sql: "DELETE FROM comments WHERE id = ?", arguments: [id.rawValue])
    }

    func setTaskAuthor(_ id: TaskID, _ accountID: String?) throws {
        if let accountID {
            try db.execute(
                sql: """
                    INSERT INTO task_authors (task_id, account_id) VALUES (?, ?)
                    ON CONFLICT (task_id) DO UPDATE SET account_id = excluded.account_id
                    """,
                arguments: [id.rawValue, accountID])
        } else {
            try db.execute(sql: "DELETE FROM task_authors WHERE task_id = ?", arguments: [id.rawValue])
        }
    }

    func insertPendingOp(_ op: PendingOp) throws -> PendingOp {
        guard try pendingOp(op.id) == nil else { throw LocalStoreError.duplicateOpID(op.id) }
        let (status, detail) = try SQLiteQueries.encodeStatus(op.status)
        // The outbox statements are prepared once per connection, like the task upsert.
        try db.cachedStatement(
            sql: """
                INSERT INTO pending_ops (id, command_id, entity, entity_id, field, value, ts, device,
                    status, status_detail, attempts, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """
        ).execute(
            arguments: [
                op.id.rawValue, op.commandID?.rawValue, op.entity.kind.rawValue, op.entity.id,
                op.field, op.value, op.ts, op.device, status, detail, op.attempts,
                op.createdAt.unixMilliseconds,
            ]
        )
        var stored = op
        stored.sequence = db.lastInsertedRowID
        return stored
    }

    func removePendingOps(_ ids: [OpID]) throws {
        let statement = try db.cachedStatement(sql: "DELETE FROM pending_ops WHERE id = ?")
        for id in ids {
            try statement.execute(arguments: [id.rawValue])
        }
    }

    func setStatus(_ status: PendingOpStatus, ofOps ids: [OpID]) throws {
        let (status, detail) = try SQLiteQueries.encodeStatus(status)
        let statement = try db.cachedStatement(sql: "UPDATE pending_ops SET status = ?, status_detail = ? WHERE id = ?")
        for id in ids {
            try statement.execute(arguments: [status, detail, id.rawValue])
        }
    }

    func incrementAttempts(ofOps ids: [OpID]) throws {
        for id in ids {
            try db.execute(
                sql: "UPDATE pending_ops SET attempts = attempts + 1 WHERE id = ?",
                arguments: [id.rawValue]
            )
        }
    }

    func writeFieldRegister(_ register: FieldRegister) throws {
        try db.execute(
            sql: """
                INSERT OR REPLACE INTO field_registers (entity, entity_id, field, value, ts, device)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
            arguments: [
                register.entity.kind.rawValue, register.entity.id, register.field,
                register.value, register.ts, register.device,
            ]
        )
    }

    func removeFieldRegisters(of entity: EntityRef) throws {
        try db.execute(
            sql: "DELETE FROM field_registers WHERE entity = ? AND entity_id = ?",
            arguments: [entity.kind.rawValue, entity.id]
        )
    }

    func setSyncCheckpoint(_ checkpoint: SyncCheckpoint) throws {
        // Avoid needless writes to encrypted pages. Compare in SQLite to
        // preserve byte identity and NULL semantics.
        let changed = """
            AND (device_id, cursor, generation, clock_last, clock_offset, last_synced_at)
                IS NOT (?1, ?2, ?3, ?4, ?5, ?6)
            """
        try db.execute(
            sql: """
                UPDATE sync_state SET device_id = ?, cursor = ?, generation = ?, clock_last = ?,
                    clock_offset = ?, last_synced_at = ?
                WHERE singleton = 1
                \(sealed ? changed : "")
                """,
            arguments: [
                checkpoint.deviceID, checkpoint.cursor, checkpoint.generation,
                checkpoint.clock.last, checkpoint.clock.offset,
                checkpoint.lastSyncedAt?.unixMilliseconds,
            ]
        )
    }

    func setSyncMetadata(_ value: Data?, for key: String) throws {
        if let value {
            if sealed {
                try db.execute(
                    sql: """
                        INSERT INTO sync_meta (key, value) VALUES (?, ?)
                        ON CONFLICT(key) DO UPDATE SET value = excluded.value
                        WHERE sync_meta.value IS NOT excluded.value
                        """, arguments: [key, value])
            } else {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO sync_meta (key, value) VALUES (?, ?)", arguments: [key, value])
            }
        } else {
            try db.execute(sql: "DELETE FROM sync_meta WHERE key = ?", arguments: [key])
        }
        // SQLite's update hook skips WITHOUT ROWID tables. A local discard changes only
        // sync_meta, so notify GRDB inside this transaction to update every open detail.
        if key.hasPrefix(RecoveredNote.keyPrefix), db.changesCount > 0 {
            try db.notifyChanges(in: Table("sync_meta"))
        }
    }

    func setTimestamp(_ ts: Int64, ofOps ids: [OpID]) throws {
        for id in ids {
            try db.execute(sql: "UPDATE pending_ops SET ts = ? WHERE id = ?", arguments: [ts, id.rawValue])
        }
    }

    func saveDraft(_ draft: Draft) throws {
        try db.execute(
            sql: """
                INSERT OR REPLACE INTO drafts (id, kind, payload, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?)
                """,
            arguments: [
                draft.id.rawValue, draft.kind.rawValue, draft.payload,
                draft.createdAt.unixMilliseconds, draft.updatedAt.unixMilliseconds,
            ]
        )
    }

    func removeDraft(_ id: DraftID) throws {
        try db.execute(sql: "DELETE FROM drafts WHERE id = ?", arguments: [id.rawValue])
    }

    func checkpoint(_ step: WriteStep) throws {
        try faultInjector?(step)
    }
}
