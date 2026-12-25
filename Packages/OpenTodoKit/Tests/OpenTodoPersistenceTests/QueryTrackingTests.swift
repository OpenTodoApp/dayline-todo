import Dispatch
import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Synchronization
import Testing
@testable import OpenTodoPersistence

/// The observed queries that run on a reader connection (``QueryTracking/fixed(_:)``). GRDB
/// takes their tables from the first run only, so every test starts where that run reads the
/// least: from an empty database, an empty outbox or a damaged value.
@Suite("Observed queries on reader connections", .serialized)
struct QueryTrackingTests {
    private static let now = Fixtures.referenceDate
    private static let calendar = Fixtures.referenceCalendar
    private static let today = CalendarDay(now, in: calendar)

    // MARK: Dependencies

    enum WriterKind: String, CaseIterable, Sendable, CustomStringConvertible {
        /// One connection, as for an encrypted account.
        case queue
        /// A file in WAL mode, as for an ordinary account.
        case pool

        var description: String { rawValue }
    }

    @Test("Every observed query follows each table it reads, from an empty database on", arguments: WriterKind.allCases)
    func followsEveryTable(kind: WriterKind) async throws {
        let writer: any DatabaseWriter =
            switch kind {
            case .queue: try DatabaseQueue()
            case .pool: try DatabasePool(path: TemporaryDatabase.makeURL().path)
            }
        let store = try SQLiteLocalStore(writer: writer, faultInjector: nil)
        let queries = Self.queries(of: store, in: writer)
        for query in queries { #expect(try await query.isCurrent(), "\(query.name) at the start") }
        try await Self.settle(writer)

        for (step, change) in Self.changes {
            try await change(store)
            for query in queries { #expect(try await query.isCurrent(), "\(query.name) after: \(step)") }
        }
    }

    @Test("An op shows on a list that had no rows when it was first read")
    func firstOp() async throws {
        let (store, pool) = try Self.pooledStore()
        let inbox = Received(store.observeInbox())
        // Without rows the query does not look at the outbox.
        #expect(await inbox.received { $0.isEmpty })
        try await Self.settle(pool)

        try await store.write { try $0.upsertTask(Self.task("inbox")) }
        #expect(await inbox.latest { $0.map(\.syncState) == [.synced] })
        // Only `pending_ops` changes, no task.
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.task("inbox"))], now: Self.now))
        #expect(await inbox.latest { $0.map(\.syncState) == [.notSynced] })
    }

    @Test("A reminder that comes or goes changes its task's sync state, though the outbox was empty at first")
    func reminderStatus() async throws {
        let (store, pool) = try Self.pooledStore()
        try await store.write { try $0.upsertTask(Self.task("inbox")) }
        let inbox = Received(store.observeInbox())
        #expect(await inbox.received { $0.count == 1 })
        try await Self.settle(pool)

        // The op names a reminder that is not stored yet, so no task is waiting.
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.reminder("r"))], now: Self.now))
        #expect(await inbox.latest { $0.map(\.syncState) == [.synced] })
        // Only `reminders` changes from here on.
        try await store.write { try $0.upsertReminder(Self.reminder("r", of: "inbox")) }
        #expect(await inbox.latest { $0.map(\.syncState) == [.notSynced] })
        try await store.write { try $0.removeReminder("r") }
        #expect(await inbox.latest { $0.map(\.syncState) == [.synced] })
    }

    // MARK: Damaged values at the start

    @Test("A project first read with a damaged op follows its sections once the op is repaired")
    func sectionsAfterDamage() async throws {
        let (store, pool) = try Self.pooledStore()
        try await store.write { tx in
            try tx.upsertProject(Project(id: "P", name: "Synthetic project"))
            try tx.upsertSection(ProjectSection(id: "S", name: "Before", projectID: "P"))
            try tx.upsertTask(Self.task("task", project: "P", section: "S"))
        }
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.task("task"))], now: Self.now))
        try await Self.setOpStatus("damaged", pool)

        // The query stops at the op, before it reads a section.
        let groups = Received(store.observeGroupedProject("P"))
        #expect(await value(from: store.observeDataHealth()) { $0.isReadFailing } != nil)
        try await Self.settle(pool)
        #expect(groups.values.isEmpty)

        try await Self.setOpStatus("pending", pool)
        #expect(await groups.latest { $0.contains { $0.section?.name == "Before" } })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
        try await store.write { try $0.upsertSection(ProjectSection(id: "S", name: "After", projectID: "P")) }
        #expect(await groups.latest { $0.contains { $0.section?.name == "After" } })
    }

    @Test("An outbox first read with a damaged op follows the last sync time once the op is repaired")
    func syncTimeAfterDamage() async throws {
        let (store, pool) = try Self.pooledStore()
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.task("task"))], now: Self.now))
        try await Self.setOpStatus("damaged", pool)

        let outbox = Received(store.observeOutbox())
        #expect(await value(from: store.observeDataHealth()) { $0.isReadFailing } != nil)
        try await Self.settle(pool)
        #expect(outbox.values.isEmpty)

        try await Self.setOpStatus("pending", pool)
        #expect(await outbox.latest { $0.sendableOpCount == 1 && $0.lastSyncedAt == nil })
        try await store.write(Self.syncedNow)
        #expect(await outbox.latest { $0.lastSyncedAt == Self.now })
    }

    @Test("A task first read with a damaged value follows its ops once it is repaired")
    func opsAfterDamage() async throws {
        let (store, pool) = try Self.pooledStore()
        try await store.write { try $0.upsertTask(Self.task("task")) }
        try await pool.write { db in try db.execute(sql: "UPDATE tasks SET label_ids = '[{}]'") }

        let task = Received(store.observeVisibleTask("task"))
        #expect(await value(from: store.observeDataHealth()) { $0.unreadableTaskCount == 1 } != nil)
        try await Self.settle(pool)
        #expect(task.values.isEmpty, "A damaged task is not a deleted one")

        try await store.write { try $0.upsertTask(Self.task("task")) }
        #expect(await task.latest { $0?.syncState == .synced })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.task("task"))], now: Self.now))
        #expect(await task.latest { $0?.syncState == .notSynced })
    }

    // MARK: Health and cancellation

    @Test("A read that fails after a commit is reported and run again until it works")
    func retries() async throws {
        let faults = ReadFaults()
        let (store, pool) = try Self.pooledStore(beforeRead: { try faults.check() })
        let inbox = Received(store.observeInbox())
        #expect(await inbox.received { $0.isEmpty })
        try await Self.settle(pool)

        faults.isFailing = true
        try await store.write { try $0.upsertTask(Self.task("inbox")) }
        #expect(await value(from: store.observeDataHealth()) { $0.isReadFailing } != nil)
        #expect(inbox.values == [[]], "The last rows stay; nothing is sent")

        faults.isFailing = false
        #expect(await inbox.latest { $0.map(\.id) == ["inbox"] })
        #expect(await value(from: store.observeDataHealth()) { $0 == .healthy } != nil)
        // The new observation follows the outbox as the first one did.
        try await Self.settle(pool)
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.task("inbox"))], now: Self.now))
        #expect(await inbox.latest { $0.map(\.syncState) == [.notSynced] })
    }

    @Test("A list that is no longer shown reads nothing more", .timeLimit(.minutes(1)))
    func dropped() async throws {
        let reads = Mutex(0)
        let (store, pool) = try Self.pooledStore(beforeRead: { reads.withLock { $0 += 1 } })
        // Wait for the initial delivery itself. A busy runner can take several seconds
        // to schedule the first read when other tests open database pools at once.
        let (shown, signal) = AsyncStream<Void>.makeStream()
        let reader = Task {
            defer { signal.finish() }
            for await _ in store.observeInbox() { signal.yield(()) }
        }
        defer { reader.cancel() }
        var first = shown.makeAsyncIterator()
        try #require(await first.next() != nil)
        reader.cancel()
        await reader.value
        try await Self.settle(pool)

        let before = reads.withLock { $0 }
        try await store.write { try $0.upsertTask(Self.task("inbox")) }
        try await Self.settle(pool)
        #expect(reads.withLock { $0 } == before)
    }

    // MARK: Connections

    @Test("A write does not wait for a list; commits made while it reads are read together")
    func writeDoesNotWait() async throws {
        let gate = ReadGate()
        let (store, pool) = try Self.pooledStore(beforeRead: { gate.pass() })
        let inbox = Received(store.observeInbox())
        #expect(await inbox.received { $0.isEmpty })
        try await Self.settle(pool)

        gate.close()
        try await store.write { try $0.upsertTask(Self.task("a")) }
        #expect(await Self.eventually { gate.waiting == 1 })
        try await store.write { try $0.upsertTask(Self.task("b", position: 2)) }
        try await store.write { try $0.upsertTask(Self.task("c", position: 3)) }
        #expect(gate.waiting == 1, "One read at a time")
        gate.open()

        #expect(await inbox.latest { $0.map(\.id) == ["a", "b", "c"] })
        try await Self.settle(pool)
        #expect(!gate.hasTimedOut, "The writes returned while the read was held back")
        #expect(gate.passedSinceClosed == 2, "The read of the first commit, and one for the other two")
    }

    /// The caches answer on the writer connection only (``CompletedTaskCounter``,
    /// ``SubtaskRowsCache``). On a reader each commit would read the whole history again.
    @Test("The completed counts and the subtask rows are read on the writer, a list is not")
    func cachesStayOnTheWriter() async throws {
        let log = StatementLog()
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            let isReader = db.configuration.readonly
            db.trace { event in
                guard case let .statement(statement) = event else { return }
                log.record(statement.sql, isReader: isReader)
            }
        }
        let pool = try DatabasePool(path: TemporaryDatabase.makeURL().path, configuration: configuration)
        let store = try SQLiteLocalStore(writer: pool, faultInjector: nil)
        try await store.write { tx in
            try tx.upsertProject(Project(id: "P", name: "Synthetic project"))
            for id: TaskID in ["parent", "first", "second"] { try tx.upsertTask(Self.task(id, project: "P")) }
            try tx.upsertTask(Self.task("child", project: "P", parent: "parent"))
        }
        let project = Received(store.observeProject("P"))
        let subtasks = Received(store.observeSubtaskRows())
        let counts = Received(store.observeCompletedTaskCounts())
        let completed = Received(store.observeCompleted(.all, limit: 5))
        #expect(await project.received { $0.count == 4 })
        #expect(await subtasks.received { $0.count == 1 })
        #expect(await counts.received { $0.isEmpty })
        #expect(await completed.received { $0.totalCount == 0 })
        try await Self.settle(pool)
        // Fills both caches.
        try await store.write { try $0.upsertTask(Self.task("first", project: "P", completed: true)) }
        #expect(await project.latest { $0.count == 3 })
        try await Self.settle(pool)

        log.clear()
        try await store.write { tx in
            try tx.upsertTask(Self.task("second", project: "P", completed: true))
            try tx.upsertTask(Self.task("child", project: "P", parent: "parent", position: 7))
        }
        #expect(await project.latest { $0.count == 2 })
        #expect(await subtasks.latest { $0.map(\.position) == [7] })
        #expect(await counts.latest { $0 == ["P": 2] })
        #expect(await completed.latest { $0.totalCount == 2 })
        try await Self.settle(pool)

        let list = "t.project_id = ? AND t.completed_at IS NULL"
        #expect(log.count(of: list, onReader: true) == 1)
        #expect(log.count(of: list, onReader: false) == 0)
        let subtaskRow = "t.parent_id IS NOT NULL AND t.id <> t.parent_id"
        #expect(log.count(of: subtaskRow, onReader: false) == 1, "Read once, for the touched parent")
        #expect(log.count(of: subtaskRow, onReader: true) == 0)
        for isReader in [false, true] {
            #expect(log.count(of: "GROUP BY t.project_id", onReader: isReader) == 0, "Nothing is counted in full")
        }
    }

    /// The file may be replaced once `closeForUpgrade()` returns.
    @Test("A commit in progress when the database closes opens no connection to the file")
    func closing() async throws {
        let connections = Mutex(0)
        var configuration = Configuration()
        configuration.prepareDatabase { _ in connections.withLock { $0 += 1 } }
        let pool = try DatabasePool(path: TemporaryDatabase.makeURL().path, configuration: configuration)
        let store = try SQLiteLocalStore(writer: pool, faultInjector: nil)
        // More lists than readers were needed so far, as they start one after the other.
        var lists: [Received<[TaskItem]>] = []
        for index in 0..<8 {
            let list = Received(store.observeProject(ProjectID("P\(index)")))
            #expect(await list.received { $0.isEmpty })
            try await Self.settle(pool)
            lists.append(list)
        }

        let isWriting = Mutex(false)
        let mayCommit = DispatchSemaphore(value: 0)
        let write = Task {
            try await store.write { tx in
                try tx.upsertTask(Self.task("task", project: "P0"))
                isWriting.withLock { $0 = true }
                // Bounded, so that a failure does not hang the suite.
                _ = mayCommit.wait(timeout: .now() + 10)
            }
        }
        #expect(await Self.eventually { isWriting.withLock { $0 } })
        let before = connections.withLock { $0 }
        let close = Task { try store.closeForUpgrade() }
        // Long enough for the close to wait for the write.
        try await Task.sleep(for: .milliseconds(50))
        mayCommit.signal()
        try await write.value
        try await close.value
        try await Task.sleep(for: .milliseconds(100))

        #expect(connections.withLock { $0 } == before)
        await #expect(throws: (any Error).self) { try await store.inboxSnapshot() }
        #expect(lists.allSatisfy { $0.values.last == [] }, "The streams stay open with their last value")
    }

    @Test("A retry count alone does not reread every subscribed list and the outbox")
    func attemptOnly() async throws {
        let reads = Mutex(0)
        let (store, pool) = try Self.pooledStore(beforeRead: { reads.withLock { $0 += 1 } })
        try await store.write { try $0.upsertTask(Self.task("task")) }
        let outbox = Received(store.observeOutbox())
        let inbox = Received(store.observeInbox())
        #expect(await outbox.latest { $0.sendableOpCount == 0 })
        #expect(await inbox.latest { $0.map(\.syncState) == [.synced] })
        try await store.applyLocalChange(LocalChange(ops: [Self.op(.task("task"))], now: Self.now))
        #expect(await outbox.latest { $0.sendableOpCount == 1 })
        #expect(await inbox.latest { $0.map(\.syncState) == [.notSynced] })
        try await Self.settle(pool)
        let before = reads.withLock { $0 }
        try await pool.write { try $0.execute(sql: "UPDATE pending_ops SET attempts = attempts + 1") }
        try await Self.settle(pool)
        #expect(reads.withLock { $0 } == before)
        try await Self.setOpStatus("failed", pool)
        #expect(await outbox.latest { $0.failedChangeCount == 1 })
    }

    @Test("An observation registered during database replacement ends before its first read")
    func lateSubscription() {
        let monitor = ReadHealthMonitor()
        let ended = Mutex(false)
        let id = UUID()
        monitor.endQueries()
        monitor.add(
            id, restart: { Issue.record("A closed query restarted") },
            end: {
                monitor.remove(id)
                ended.withLock { $0 = true }
            })
        #expect(ended.withLock { $0 })
        monitor.update(id, unreadable: nil, isFailing: true)
        monitor.retry()
    }

    // MARK: - Data

    private static func task(
        _ id: TaskID, project: ProjectID? = nil, section: SectionID? = nil, parent: TaskID? = nil,
        position: Double = 1, completed: Bool = false
    ) -> TaskItem {
        TaskItem(
            id: id, title: "Synthetic \(id.rawValue)", completedAt: completed ? now : nil, projectID: project,
            sectionID: section, parentID: parent, createdAt: now, position: position)
    }

    private static func reminder(_ id: ReminderID, of task: TaskID) -> Reminder {
        Reminder(id: id, taskID: task, kind: .absolute, fireAt: now)
    }

    private static func op(_ entity: EntityRef) -> LocalOp {
        LocalOp(entity: entity, field: "synthetic", value: json("1"))
    }

    @Sendable private static func syncedNow(_ tx: any LocalStoreTransaction) throws {
        var checkpoint = try tx.syncCheckpoint()
        checkpoint.lastSyncedAt = now
        try tx.setSyncCheckpoint(checkpoint)
    }

    /// One task for every list; each list of ``queries(of:in:)`` holds at least one of them.
    private static var tasks: [TaskItem] {
        var due = task("due", project: "P", section: "S", parent: "parent")
        due.due = .allDay(today)
        due.labelIDs = ["L"]
        due.assigneeID = "me"
        var later = task("later", project: "P")
        later.due = .allDay(today.adding(days: 3))
        var planned = task("planned")
        planned.sector = .week(containing: today)
        return [task("inbox"), task("parent", project: "P"), due, later, planned, task("done", completed: true)]
    }

    private static let reminders: [Reminder] = tasks.map { reminder(ReminderID("r-\($0.id.rawValue)"), of: $0.id) }

    /// Changes from an empty database on. Most touch one table only, so that a query which
    /// does not follow that table is left behind.
    private static let changes: [(String, @Sendable (SQLiteLocalStore) async throws -> Void)] = [
        ("the tasks", { store in try await store.write { tx in for task in tasks { try tx.upsertTask(task) } } }),
        (
            "an op of each task",
            { store in
                _ = try await store.applyLocalChange(LocalChange(ops: tasks.map { op(.task($0.id)) }, now: now))
            }
        ),
        (
            "the ops failed",
            { store in
                try await store.markOpsFailed(store.pendingOps(.all, limit: nil).map(\.id), error: .offline)
            }
        ),
        ("the ops sent again", { try await $0.retryFailedOps() }),
        (
            "the ops acknowledged",
            { store in
                try await store.acknowledgeOps(store.pendingOps(.all, limit: nil).map(\.id))
            }
        ),
        (
            "the reminders, with an empty outbox",
            { store in
                try await store.write { tx in for reminder in reminders { try tx.upsertReminder(reminder) } }
            }
        ),
        (
            "an op of each reminder",
            { store in
                _ = try await store.applyLocalChange(LocalChange(ops: reminders.map { op(.reminder($0.id)) }, now: now))
            }
        ),
        (
            "the reminders removed",
            { store in
                try await store.write { tx in for reminder in reminders { try tx.removeReminder(reminder.id) } }
            }
        ),
        (
            "the reminders back",
            { store in
                try await store.write { tx in for reminder in reminders { try tx.upsertReminder(reminder) } }
            }
        ),
        (
            "the reminders' ops refused",
            { store in
                let refusals = try await store.pendingOps(.all, limit: nil).map {
                    OpRejection(opID: $0.id, reason: "test")
                }
                try await store.write { try $0.markOpsRejected(refusals) }
            }
        ),
        ("the project", { try await $0.write { try $0.upsertProject(Project(id: "P", name: "Synthetic")) } }),
        (
            "the section",
            { store in
                try await store.write {
                    try $0.upsertSection(ProjectSection(id: "S", name: "Synthetic", projectID: "P"))
                }
            }
        ),
        (
            "the section renamed",
            { store in
                try await store.write { try $0.upsertSection(ProjectSection(id: "S", name: "Renamed", projectID: "P")) }
            }
        ),
        ("the label", { try await $0.write { try $0.upsertLabel(TaskLabel(id: "L", name: "Synthetic")) } }),
        (
            "the label deleted",
            { store in
                try await store.write { try $0.upsertLabel(TaskLabel(id: "L", name: "Synthetic", deletedAt: now)) }
            }
        ),
        ("the label restored", { try await $0.write { try $0.upsertLabel(TaskLabel(id: "L", name: "Synthetic")) } }),
        (
            "the project archived",
            { store in
                try await store.write { try $0.upsertProject(Project(id: "P", name: "Synthetic", isArchived: true)) }
            }
        ),
        (
            "the project back from the archive",
            { store in
                try await store.write { try $0.upsertProject(Project(id: "P", name: "Synthetic")) }
            }
        ),
        ("the project deleted", { try await $0.write { try $0.setProjectDeletedAt("P", now) } }),
        ("the project restored", { try await $0.write { try $0.setProjectDeletedAt("P", nil) } }),
        ("a sync that brings nothing", { try await $0.write(syncedNow) }),
        (
            "the parent completed",
            { try await $0.write { try $0.upsertTask(task("parent", project: "P", completed: true)) } }
        ),
        ("the parent open again", { try await $0.write { try $0.upsertTask(task("parent", project: "P")) } }),
        (
            "the tasks removed",
            { store in
                try await store.write { tx in for task in tasks { try tx.removeTask(task.id) } }
            }
        ),
    ]

    /// An observed query beside the same read made directly.
    private struct Query: Sendable {
        var name: String
        /// Whether the stream's latest value is, or soon becomes, what the store holds now.
        var isCurrent: @Sendable () async throws -> Bool

        init<Value: Sendable & Equatable>(
            _ name: String, _ stream: AsyncStream<Value>, in reader: any DatabaseReader,
            _ read: @escaping @Sendable (Database) throws -> Value
        ) {
            let received = Received(stream)
            self.name = name
            isCurrent = {
                let expected = try await reader.read(read)
                return await received.latest { $0 == expected }
            }
        }
    }

    /// Every query that is opted into ``QueryTracking/fixed(_:)``.
    private static func queries(of store: SQLiteLocalStore, in db: any DatabaseReader) -> [Query] {
        let (now, calendar) = (now, calendar)
        return [
            Query("Spotlight", store.observeSpotlightTasks(calendar: calendar, now: { now }), in: db) {
                try SQLiteQueries.spotlightTasks($0, now: now, calendar: calendar)
            },
            Query("Today", store.observeToday(calendar: calendar, now: { now }), in: db) {
                try SQLiteQueries.today($0, now: now, calendar: calendar)
            },
            Query("Today's rows", store.observeTodayRows(calendar: calendar, now: { now }), in: db) {
                try SQLiteQueries.today($0, now: now, calendar: calendar, includeDetails: false)
            },
            Query("Upcoming", store.observeUpcoming(calendar: calendar, now: { now }), in: db) {
                try SQLiteQueries.upcoming($0, now: now, calendar: calendar)
            },
            Query("Upcoming's rows", store.observeUpcomingRows(calendar: calendar, now: { now }), in: db) {
                try SQLiteQueries.upcoming($0, now: now, calendar: calendar, includeDetails: false)
            },
            Query("the open counts", store.observeOpenTaskCounts(calendar: calendar, now: { now }), in: db) {
                try SQLiteQueries.openTaskCounts($0, now: now, calendar: calendar)
            },
            Query("Inbox", store.observeInbox(), in: db) { try SQLiteQueries.inbox($0) },
            Query("Inbox's rows", store.observeInboxRows(), in: db) {
                try SQLiteQueries.inbox($0, includeDetails: false)
            },
            Query("Planned", store.observePlanned(), in: db) { try SQLiteQueries.planned($0) },
            Query("Assigned to me", store.observeAssigned(to: "me"), in: db) {
                try SQLiteQueries.assigned($0, to: "me")
            },
            Query("the project", store.observeProject("P"), in: db) { try SQLiteQueries.projectTasks($0, id: "P") },
            Query("the project's rows", store.observeProjectRows("P"), in: db) {
                try SQLiteQueries.projectTasks($0, id: "P", includeDetails: false)
            },
            Query("the grouped project", store.observeGroupedProject("P"), in: db) {
                try SQLiteQueries.groupedProject($0, projectID: "P")
            },
            Query("the grouped project's rows", store.observeGroupedProjectRows("P"), in: db) {
                try SQLiteQueries.groupedProject($0, projectID: "P", includeDetails: false)
            },
            Query("Search", store.observeSearch("synthetic"), in: db) {
                try SQLiteQueries.search($0, text: "synthetic")
            },
            Query("Search's rows", store.observeSearchRows("synthetic"), in: db) {
                try SQLiteQueries.search($0, text: "synthetic", includeDetails: false)
            },
            Query("the label's tasks", store.observeLabelTasks("L"), in: db) {
                try SQLiteQueries.labelTasks($0, labelID: "L")
            },
            Query("the label counts", store.observeLabelCounts(), in: db) { try SQLiteQueries.labelCounts($0) },
            Query("the subtasks", store.observeSubtasks(of: "parent"), in: db) {
                try SQLiteQueries.subtasks($0, parentID: "parent")
            },
            Query("the visible task", store.observeVisibleTask("due"), in: db) {
                try SQLiteQueries.visibleTask($0, id: "due")
            },
            Query("the visible ancestors", store.observeVisibleAncestors(from: ["due", "parent"]), in: db) {
                try SQLiteQueries.visibleAncestors($0, from: ["due", "parent"])
            },
            Query("the outbox", store.observeOutbox(), in: db) { try SQLiteQueries.outboxSummary($0) },
            Query(
                "completed today", store.observeCompletedToday(calendar: calendar, dayStartMinutes: 0, now: { now }),
                in: db
            ) {
                try SQLiteQueries.completedToday($0, now: now, calendar: calendar, dayStartMinutes: 0)
            },
        ]
    }

    // MARK: - Support

    /// A store on a file in WAL mode; `beforeRead` is called before every observed query.
    private static func pooledStore(
        beforeRead: SQLiteLocalStore.ReadFaultInjector? = nil
    ) throws -> (SQLiteLocalStore, DatabasePool) {
        let pool = try DatabasePool(path: TemporaryDatabase.makeURL().path)
        let store = try SQLiteLocalStore(
            writer: pool, faultInjector: nil, readFaultInjector: beforeRead, retryDelay: { _ in .milliseconds(5) })
        return (store, pool)
    }

    /// Returns once every observation that sent its first value follows the commits: GRDB
    /// reads that value first and registers with the writer after it. Before that, a commit
    /// makes the query run once more and take its tables from there. Every reader is free then.
    private static func settle(_ writer: any DatabaseWriter) async throws {
        try await writer.barrierWriteWithoutTransaction { _ in }
    }

    /// Sets the status of every op, also to one the table's constraint refuses.
    private static func setOpStatus(_ status: String, _ pool: DatabasePool) async throws {
        try await pool.writeWithoutTransaction { db in
            try db.execute(sql: "PRAGMA ignore_check_constraints = ON")
            try db.execute(sql: "UPDATE pending_ops SET status = ?", arguments: [status])
            try db.execute(sql: "PRAGMA ignore_check_constraints = OFF")
        }
    }

    private static func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
        return condition()
    }
}

/// Holds the observed queries back while closed, each for at most five seconds.
private final class ReadGate: Sendable {
    private struct State {
        var isClosed = false
        var waiting = 0
        var passedSinceClosed = 0
        var hasTimedOut = false
    }

    private let state = Mutex(State())
    private let opened = DispatchSemaphore(value: 0)

    var waiting: Int { state.withLock { $0.waiting } }
    var passedSinceClosed: Int { state.withLock { $0.passedSinceClosed } }
    var hasTimedOut: Bool { state.withLock { $0.hasTimedOut } }

    func close() {
        state.withLock { ($0.isClosed, $0.passedSinceClosed) = (true, 0) }
    }

    func open() {
        let waiting = state.withLock { state in
            state.isClosed = false
            return state.waiting
        }
        for _ in 0..<waiting { opened.signal() }
    }

    func pass() {
        let waits = state.withLock { state in
            state.passedSinceClosed += 1
            if state.isClosed { state.waiting += 1 }
            return state.isClosed
        }
        guard waits else { return }
        let result = opened.wait(timeout: .now() + 5)
        state.withLock { state in
            state.waiting -= 1
            if result == .timedOut { state.hasTimedOut = true }
        }
    }
}

/// The statements the connections of a pool run, by the kind of connection.
private final class StatementLog: Sendable {
    private let statements = Mutex<[(sql: String, isReader: Bool)]>([])

    func record(_ sql: String, isReader: Bool) {
        statements.withLock { $0.append((sql, isReader)) }
    }

    func clear() {
        statements.withLock { $0 = [] }
    }

    func count(of text: String, onReader isReader: Bool) -> Int {
        statements.withLock { $0.count(where: { $0.isReader == isReader && $0.sql.contains(text) }) }
    }
}

extension Received {
    /// `true` once the latest value sent satisfies `predicate`; `false` after `timeout`.
    func latest(timeout: Duration = .seconds(5), _ predicate: (Element) -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if let last = values.last, predicate(last) { return true }
            try? await Task.sleep(for: .milliseconds(2))
        }
        return values.last.map(predicate) ?? false
    }
}
