import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// What only the SQLite store has: migrations, a file that outlives the process, the
/// schema's indexes and the FTS index.
@Suite("SQLiteLocalStore")
struct SQLiteLocalStoreTests {
    let now = Fixtures.referenceDate

    @Test("An async read after the connection closes throws before entering the transaction", arguments: [false, true])
    func readAfterClose(pooled: Bool) async throws {
        let store = try pooled ? SQLiteLocalStore(fileURL: TemporaryDatabase.makeURL()) : SQLiteLocalStore.inMemory()
        try store.closeForUpgrade()
        do {
            try await store.read { _ -> Void in Issue.record("Read entered a closed connection") }
            Issue.record("The closed store accepted a read")
        } catch let error as DatabaseError {
            #expect(error.resultCode == .SQLITE_MISUSE)
        }
    }

    @Test("An ordinary account can reopen while the previous connection finishes a short transaction")
    func briefWriterOverlap() throws {
        let url = try TemporaryDatabase.makeURL()
        let original = try SQLiteLocalStore(fileURL: url)
        try original.bindOrdinaryUser("alice")
        try original.closeForUpgrade()

        let previous = try DatabaseQueue(path: url.path)
        let locked = DispatchSemaphore(value: 0)
        previous.asyncWriteWithoutTransaction { db in
            do {
                try db.inTransaction(.immediate) {
                    locked.signal()
                    Thread.sleep(forTimeInterval: 0.1)
                    return .commit
                }
            } catch {
                Issue.record(error)
            }
        }
        try #require(locked.wait(timeout: .now() + 5) == .success)
        let reopened = try SQLiteLocalStore(fileURL: url)
        try reopened.bindOrdinaryUser("alice")
        #expect(throws: DatabaseUnavailable.self) { try reopened.bindOrdinaryUser("bob") }
    }

    @Test("An empty database is migrated to the latest schema")
    func migrationFromEmptyDatabase() async throws {
        let url = try TemporaryDatabase.makeURL()
        #expect(!FileManager.default.fileExists(atPath: url.path))
        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(SQLiteLocalStore.knownMigrations == [
            "v1", "v2", "v3", "v4", "v5", "v6", "v7", "v8", "v9", "v10", "v11", "v12",
            "v13", "v14", "v15", "v16", "v17", "v18", "v19", "v20-index", "v21",
        ])

        let queue = try DatabaseQueue(path: url.path)
        let tables = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name")
        }
        for table in [
            "tasks", "projects", "pending_ops", "field_registers", "sync_state", "drafts", "tasks_fts", "sections", "labels",
            "comments", "task_authors",
        ] {
            #expect(tables.contains(table), "missing table \(table)")
        }
        let indexes = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }
        for index in ["tasks_open_by_due", "tasks_open_by_project", "pending_ops_by_entity", "sections_by_project"] {
            #expect(indexes.contains(index), "missing index \(index)")
        }
        let checkpoint = try await store.syncCheckpoint()
        #expect(checkpoint.deviceID.hasPrefix("opentodo-apple:"))
        #expect(checkpoint.cursor == 0)
    }

    @Test("An on-disk main v12 account applies all five performance migrations")
    func migrationFromMainV12() async throws {
        let url = try TemporaryDatabase.makeURL()
        let task = TaskItem(id: "synthetic-task", title: "Synthetic orchid", labelIDs: ["synthetic-label"], createdAt: now)
        let reminder = Reminder(id: "synthetic-reminder", taskID: task.id, kind: .absolute, fireAt: now)
        let pending = LocalOp(entity: .task(task.id), field: "title", value: json("\"Synthetic orchid\""))
        let checkpoint = SyncCheckpoint(deviceID: "synthetic-device", cursor: 42)
        do {
            let queue = try DatabaseQueue(path: url.path)
            let migrator = SQLiteSchema.migrator(deviceID: { checkpoint.deviceID })
            try migrator.migrate(queue, upTo: "v12")
            try await queue.write { db in
                #expect(try migrator.appliedMigrations(db).last == "v12")
                let tx = SQLiteTransaction(db: db, faultInjector: nil)
                try tx.upsertLabel(TaskLabel(id: "synthetic-label", name: "Synthetic label"))
                try OlderSchema.write(db) { try $0.upsertTask(task) }
                try tx.upsertReminder(reminder)
                try tx.setSyncCheckpoint(checkpoint)
                _ = try tx.enqueue([pending], commandID: nil, now: task.createdAt)
            }
        }

        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await store.syncCheckpoint().cursor == checkpoint.cursor)
        #expect(try await store.syncCheckpoint().deviceID == checkpoint.deviceID)
        #expect(try await store.pendingOps(.sendable, limit: 1).map(\.id) == [pending.id])
        #expect(try await store.labelTasksSnapshot("synthetic-label").map(\.id) == [task.id])
        #expect(try await store.searchSnapshot("orchid").map(\.id) == [task.id])
        #expect(try await store.reminderSnapshot().reminders.map(\.id) == [reminder.id])

        let queue = try DatabaseQueue(path: url.path)
        let indexes = try await queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'index'")
        }
        for index in [
            "reminders_scheduling", "field_registers_by_kind_field", "pending_ops_sendable_by_sequence",
            "pending_ops_sendable_by_entity", "task_label_membership_by_task",
        ] {
            #expect(indexes.contains(index), "missing index \(index)")
        }
    }

    @Test("Reopening a database keeps data, device ID, cursor, generation and clock, and migrates nothing twice")
    func reopen() async throws {
        let url = try TemporaryDatabase.makeURL()
        let first = try SQLiteLocalStore(fileURL: url)
        try await seed(first, Fixtures.sample(.english))
        let op = LocalOp(entity: .task("t1"), field: "title", value: json("\"T\""))
        try await first.applyLocalChange(LocalChange(
            commandID: "c1", tasks: [TaskItem(id: "t1", title: "T", createdAt: now)], ops: [op], now: now))
        try await first.applyServerChanges(ServerChanges(cursor: 77, generation: "g1", syncedAt: now))
        try await first.saveDraft(Draft(id: "d1", kind: .quickAdd, payload: json("{}"), createdAt: now))
        let before = try await StoreDump(first, taskIDs: ["t1", T.buyMilk.en])

        let second = try SQLiteLocalStore(fileURL: url)
        #expect(try await StoreDump(second, taskIDs: ["t1", T.buyMilk.en]) == before)
        #expect(try await second.appliedMigrations() == SQLiteLocalStore.knownMigrations)
        #expect(try await second.syncCheckpoint().cursor == 77)
        #expect(try await second.syncCheckpoint().generation == "g1")
        #expect(try await second.searchSnapshot("milk").map(\.id) == [T.buyMilk.en])
    }

    @Test("A crash in the middle of applying server changes leaves the file as it was")
    func crashThenReopen() async throws {
        let url = try TemporaryDatabase.makeURL()
        let faults = FaultSwitch()
        let store = try SQLiteLocalStore(fileURL: url, faultInjector: { try faults.check($0) })
        try await seed(store, Fixtures.sample(.english))
        let op = LocalOp(entity: .task(T.buyMilk.en), field: "title", value: json("\"Milk\""))
        try await store.applyLocalChange(LocalChange(commandID: "c1", ops: [op], now: now))
        try await store.applyServerChanges(ServerChanges(cursor: 5, generation: "g1"))
        let ids: [TaskID] = [T.buyMilk.en, T.callPlumber.en, "pulled"]
        let before = try await StoreDump(store, taskIDs: ids)

        faults.fail(at: .serverCursorAdvanced)
        await #expect(throws: SimulatedCrash.self) {
            try await store.applyServerChanges(ServerChanges(
                acknowledged: [op.id],
                tasks: [TaskItem(id: "pulled", title: "Pulled", createdAt: now)],
                purged: [.task(T.callPlumber.en)],
                cursor: 9, generation: "g1"))
        }

        let reopened = try SQLiteLocalStore(fileURL: url)
        #expect(try await StoreDump(reopened, taskIDs: ids) == before)
        #expect(try await reopened.pendingOps(.sendable, limit: nil).map(\.id) == [op.id])
        #expect(try await reopened.syncCheckpoint().cursor == 5)
    }

    @Test("Task lists and detail only decode outbox statuses attached to their own rows")
    func unrelatedOutboxStatus() async throws {
        let queue = try DatabaseQueue()
        let store = try SQLiteLocalStore(writer: queue, faultInjector: nil)
        let task = TaskItem(id: "visible", title: "Needle", notes: "Synthetic note",
                            due: .allDay(CalendarDay(now, in: Fixtures.referenceCalendar)),
                            projectID: "project", createdAt: now)
        try await store.write { tx in
            try tx.upsertProject(Project(id: "project", name: "Synthetic"))
            try tx.upsertTask(task)
        }
        let op = LocalOp(entity: .task("unrelated"), field: "title", value: json("\"Missing\""))
        try await store.applyLocalChange(LocalChange(commandID: "c1", ops: [op], now: now))
        // A failed operation requires an encoded error. The unrelated row should never
        // be decoded by a query for the one visible task.
        try await queue.write { db in
            try db.execute(sql: "UPDATE pending_ops SET status = 'failed', status_detail = NULL")
        }
        #expect(try await store.visibleTaskSnapshot(task.id) == task)
        #expect(try await store.todaySnapshot(now: now, calendar: Fixtures.referenceCalendar).all == [task])
        #expect(try await store.groupedProjectSnapshot("project").flatMap(\.tasks) == [task])
        #expect(try await store.searchSnapshot("needle") == [task])
    }

    @Test("Projected list badges include reminder operations in outbox order")
    func projectedReminderStatus() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let task = TaskItem(id: "task", title: "Synthetic title", projectID: "project", createdAt: now)
        let reminder = Reminder(id: "reminder", taskID: task.id, kind: .absolute)
        let taskOp = LocalOp(entity: .task(task.id), field: "title", value: json("\"Synthetic title\""))
        let reminderOp = LocalOp(entity: .reminder(reminder.id), field: "fire_at", value: json("null"))
        try await store.applyLocalChange(LocalChange(
            tasks: [task], reminders: [reminder], ops: [taskOp, reminderOp], now: now))
        try await store.markOpsFailed([taskOp.id], error: .offline)
        try await store.markOpsFailed([reminderOp.id], error: .timeout())

        var rows = store.observeProjectRows("project").makeAsyncIterator()
        #expect(await rows.next()?.first?.syncState == .failed(.timeout()))
        #expect(try await store.visibleTaskSnapshot(task.id)?.syncState == .failed(.timeout()))
    }

    @Test("Today, Inbox and Project queries use the partial indexes")
    func queryPlans() async throws {
        let url = try TemporaryDatabase.makeURL()
        _ = try SQLiteLocalStore(fileURL: url)
        let queue = try DatabaseQueue(path: url.path)
        func plan(_ sql: String) async throws -> String {
            try await queue.read { db in
                try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql).map { $0["detail"] as String }
                    .joined(separator: " | ")
            }
        }
        let today = try await plan("""
            SELECT * FROM tasks t WHERE t.completed_at IS NULL AND t.deleted_at IS NULL
                AND t.due_date IS NOT NULL AND t.due_date <= '2026-03-13'
            """)
        #expect(today.contains("tasks_open_by_due"), "\(today)")
        let inbox = try await plan("""
            SELECT * FROM tasks t WHERE t.completed_at IS NULL AND t.deleted_at IS NULL
                AND t.project_id IS NULL AND t.due_date IS NULL
            """)
        #expect(inbox.contains("tasks_open_by_project"), "\(inbox)")
        let project = try await plan("""
            SELECT * FROM tasks t WHERE t.project_id = 'p' AND t.completed_at IS NULL AND t.deleted_at IS NULL
            """)
        #expect(project.contains("tasks_open_by_project"), "\(project)")
    }

    @Test("The full-text index follows inserts, edits and deletes")
    func ftsFollowsRows() async throws {
        let store = try SQLiteLocalStore.inMemory()
        let original = TaskItem(id: "t1", title: "Café crème", notes: "Ask about Überweisung", createdAt: now)
        try await store.write { try $0.upsertTask(original) }
        #expect(try await store.searchSnapshot("cafe").map(\.id) == ["t1"])
        #expect(try await store.searchSnapshot("uberw").map(\.id) == ["t1"])

        var edited = original
        edited.title = "Tea"
        edited.notes = nil
        try await store.write { [edited] in try $0.upsertTask(edited) }
        #expect(try await store.searchSnapshot("cafe").isEmpty)
        #expect(try await store.searchSnapshot("uberw").isEmpty)
        #expect(try await store.searchSnapshot("tea").map(\.id) == ["t1"])

        try await store.applyServerChanges(ServerChanges(purged: [.task("t1")], cursor: 1))
        #expect(try await store.searchSnapshot("tea").isEmpty)
    }
}
