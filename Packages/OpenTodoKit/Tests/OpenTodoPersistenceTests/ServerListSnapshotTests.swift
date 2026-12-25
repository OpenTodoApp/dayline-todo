import Foundation
import GRDB
import OpenTodoFixtures
import OpenTodoModel
import Testing
@testable import OpenTodoPersistence

/// Issue #58: one list of an inactive ordinary account, read from its file. Invented data only.
@Suite("Server list snapshot of an inactive account")
struct ServerListSnapshotTests {
    private static let user = "user-1"
    private let now = Fixtures.referenceDate
    private let calendar = Fixtures.referenceCalendar
    private var today: CalendarDay { CalendarDay(now, in: calendar) }

    /// A closed account file. `edit` runs last, to break one property.
    private func file(
        user: String? = ServerListSnapshotTests.user, tasks: [TaskItem] = [], projects: [Project] = [],
        workspaces: Data? = nil,
        edit: (@Sendable (Database) throws -> Void)? = nil
    ) async throws -> URL {
        let url = try TemporaryDatabase.makeURL()
        let store = try SQLiteLocalStore(fileURL: url)
        try await store.write { tx in
            for project in projects { try tx.upsertProject(project) }
            for task in tasks { try tx.upsertTask(task) }
            if let user { try tx.setSyncMetadata(Data(user.utf8), for: "account_user_id") }
            if let workspaces { try tx.setSyncMetadata(workspaces, for: "workspaces") }
        }
        try store.closeForUpgrade()
        if let edit {
            let queue = try DatabaseQueue(path: url.path)
            try await queue.write { db in try edit(db) }
            try queue.close()
        }
        return url
    }

    private func read(
        _ url: URL, _ query: ServerListQuery = .inbox, user: String = ServerListSnapshotTests.user
    ) async throws -> ServerListSnapshot {
        try await ServerListSnapshot.read(fileURL: url, userID: user, query: query, now: now, calendar: calendar)
    }

    private func task(
        _ id: TaskID, _ title: String = "Invented errand", due: Int? = nil, evening: Bool = false,
        project: ProjectID? = nil, parent: TaskID? = nil, assignee: UserID? = nil
    ) -> TaskItem {
        var task = TaskItem(id: id, title: title, evening: evening, projectID: project, createdAt: now)
        task.due = due.map { Due(date: today.adding(days: $0)) }
        task.parentID = parent
        task.assigneeID = assignee
        return task
    }

    @Test("Every list has the rows and order of the open store")
    func lists() async throws {
        let url = try await file(
            tasks: [
                task("evening", due: 0, evening: true), task("today", due: 0), task("overdue", due: -1),
                task("later", due: 5), task("tomorrow", due: 1), task("inbox", "Zebra café"),
                task("mine", project: "p", assignee: "user-1"), task("other", project: "p", assignee: "user-2"),
                task("archived", "Zebra archive", project: "old", assignee: "user-1"),
            ],
            projects: [
                Project(id: "p", name: "Garden", position: 1),
                Project(id: "old", name: "Shed", position: 2, isArchived: true),
            ])

        let current = try await read(url, .today)
        #expect(current.tasks.map(\.id) == ["overdue", "today", "evening"])
        #expect(
            current.rows.sections == [
                "overdue": .today(.overdue), "today": .today(.today), "evening": .today(.evening),
            ])
        let later = try await read(url, .upcoming)
        #expect(later.tasks.map(\.id) == ["tomorrow", "later"])
        #expect(
            later.rows.sections == [
                "tomorrow": .upcoming(today.adding(days: 1)), "later": .upcoming(today.adding(days: 5)),
            ])
        #expect(try await read(url, .inbox).tasks.map(\.id) == ["inbox"])
        #expect(try await read(url, .assigned).tasks.map(\.id) == ["mine"])
        #expect(try Set(await read(url, .search("zeb")).tasks.map(\.id)) == ["inbox", "archived"])
        #expect(try await read(url, .search("CAFE")).tasks.map(\.id) == ["inbox"])
        #expect(try await read(url, .search("  ")).tasks.isEmpty)
        // WorkspaceScope needs the archived project too.
        #expect(try await read(url).projects.map(\.id) == ["p", "old"])
        #expect(try await read(url).workspaces.isEmpty)
    }

    @Test("An open subtask of a completed task is in none of them, whatever that account's setting")
    func completedParent() async throws {
        var parent = task("parent", "Zebra parent")
        parent.completedAt = now
        let url = try await file(
            tasks: [
                parent, task("child", "Zebra child", due: 0, parent: "parent"),
                task("deep", "Zebra deep", due: 3, parent: "child", assignee: "user-1"),
                task("orphan", parent: "missing"),
            ])
        for setting in SubtaskSetting.allCases {
            let store = try SQLiteLocalStore(fileURL: url)
            try await setting.store(in: store)
            try store.closeForUpgrade()
            #expect(try await read(url, .today).tasks.isEmpty)
            #expect(try await read(url, .upcoming).tasks.isEmpty)
            #expect(try await read(url, .inbox).tasks.map(\.id) == ["orphan"])
            #expect(try await read(url, .assigned).tasks.isEmpty)
            #expect(try await read(url, .search("zebra")).tasks.map(\.id) == ["parent"])
        }
    }

    @Test("A cancelled search returns no snapshot and leaves the next read alone")
    func cancelledSearch() async throws {
        let url = try await file(tasks: [task("match", "Wisteria")])
        let superseded = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await read(url, .search("wist"))
        }
        await #expect(throws: CancellationError.self) { try await superseded.value }
        #expect(try await read(url, .search("wisteria")).tasks.map(\.id) == ["match"])
    }

    @Test("The inactive Assigned list reads previews and leaves full notes intact")
    func assignedNotes() async throws {
        var item = task("assigned", assignee: "user-1")
        let notes = String(repeating: "Long note ", count: 500)
        item.notes = notes
        let url = try await file(tasks: [item])
        let result = try await read(url, .assigned)
        #expect(result.tasks.first?.notes == String(notes.prefix(SQLiteQueries.rowNotesLength)))
        let store = try SQLiteLocalStore(fileURL: url)
        #expect(try await store.assignedSnapshot(to: "user-1").first?.notes == notes)
    }

    /// Includes reopening the file, validating all live rows, FTS and parent resolution.
    /// Keep the number of matches constant. Wall time is diagnostic, never a pass threshold.
    @Test(
        "Search a closed server with long notes",
        .enabled(if: ProcessInfo.processInfo.environment["DAYLINE_SERVER_SEARCH_TIMING"] == "1"))
    func searchTiming() async throws {
        let notes = String(repeating: "garden work log ", count: 128)
        for count in [1_000, 50_000] {
            let rows = (0..<count).map { index in
                var row = task(
                    TaskID("t-\(index)"), index == count - 1 ? "Wisteria" : "Job \(index)",
                    parent: index == count - 1 ? "t-0" : nil)
                row.notes = notes
                return row
            }
            let url = try await fileWithoutIndexes(rows)
            defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            for indexed in [false, true] {
                if indexed { try SQLiteLocalStore(fileURL: url).closeForUpgrade() }
                var durations: [Duration] = []
                for _ in 0..<7 {
                    let start = ContinuousClock.now
                    let result = try await read(url, .search("wisteria"))
                    durations.append(start.duration(to: .now))
                    try #require(result.tasks.map(\.id) == [TaskID("t-\(count - 1)")])
                    try #require(result.parents["t-0"]?.title == "Job 0")
                }
                let median = durations.sorted()[durations.count / 2]
                print("Closed server search, \(indexed ? "indexed" : "no indexes"), \(count) tasks, 2 KiB per note, median of 7: \(median)")
            }
        }
    }

    /// A closed file with every migration except the optional index-only ones, which an
    /// ordinary open adds later (``SQLiteSchema/isIndexOnly(_:)``).
    private func fileWithoutIndexes(_ tasks: [TaskItem]) async throws -> URL {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "test-device" }).migrate(queue)
        try await queue.write { db in
            try db.execute(sql: "DROP INDEX tasks_envelope_candidates")
            try db.execute(sql: "DROP INDEX projects_envelope_candidates")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v20-index'")
            let tx = SQLiteTransaction(db: db, faultInjector: nil)
            try tx.setSyncMetadata(Data(Self.user.utf8), for: "account_user_id")
            try tx.upsertProject(Project(id: "p", name: "Garden"))
            for task in tasks { try tx.upsertTask(task) }
        }
        try queue.close()
        return url
    }

    @Test("An ordinary open indexes existing envelopes without changing the read-only account checks")
    func candidateMigration() async throws {
        var other = task("other", "Other")
        other.completedAt = now
        other.notes = "enc:v42:invented"
        let url = try await fileWithoutIndexes([task("one", "Wisteria"), other])
        let old = try Data(contentsOf: url)
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url, .search("Wisteria")) }
        #expect(try Data(contentsOf: url) == old)
        try SQLiteLocalStore(fileURL: url).closeForUpgrade()
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url, .search("Wisteria")) }

        let queue = try DatabaseQueue(path: url.path)
        let plan = try await queue.read { db in
            try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + ServerListSnapshot.envelopeCandidates)
                .map { $0["detail"] as String }
        }
        #expect(plan.contains { $0.contains("tasks_envelope_candidates") }, "\(plan)")
        #expect(plan.contains { $0.contains("projects_envelope_candidates") }, "\(plan)")
        try await queue.write { try $0.execute(sql: "UPDATE tasks SET deleted_at = 1 WHERE id = 'other'") }
        #expect(try await read(url).tasks.map(\.id) == ["one"])
        try await queue.write { try $0.execute(sql: "UPDATE tasks SET deleted_at = NULL WHERE id = 'other'") }
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
        try await queue.write { try $0.execute(sql: "UPDATE tasks SET notes = NULL WHERE id = 'other'") }
        #expect(try await read(url).tasks.map(\.id) == ["one"])
        try await queue.write { try $0.execute(sql: "UPDATE projects SET name = 'enc:v7:invented'") }
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
        try queue.close()
    }

    @Test("An account without the optional indexes and any placeholders remains readable without installing them")
    func withoutIndexes() async throws {
        let url = try await fileWithoutIndexes([task("one")])
        let before = try Data(contentsOf: url)
        #expect(try await read(url).tasks.map(\.id) == ["one"])
        #expect(try Data(contentsOf: url) == before)
    }

    /// The estimates of v21 (issue #68) are a column, not an index, so this version cannot
    /// read an account's file from before it. Reading never migrates it: the account's list
    /// is unavailable until the account itself is opened once after the update.
    @Test("An account last opened before v21 is unavailable and unchanged until it is opened once")
    func previousSchema() async throws {
        let url = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: url.path)
        try SQLiteSchema.migrator(deviceID: { "test-device" }).migrate(queue, upTo: "v20-index")
        let row = task("one")
        try await queue.write { db in
            try OlderSchema.write(db) { tx in
                try tx.setSyncMetadata(Data(Self.user.utf8), for: "account_user_id")
                try tx.upsertTask(row)
            }
        }
        try queue.close()
        let before = try Data(contentsOf: url)
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
        #expect(try Data(contentsOf: url) == before)

        try SQLiteLocalStore(fileURL: url).closeForUpgrade()
        #expect(try await read(url).tasks.map(\.id) == ["one"])
    }

    @Test("Workspaces and all ancestors come along, and place a deep subtask")
    func scope() async throws {
        let workspaces = [
            Workspace(id: "home", name: "Personal", isDefault: true), Workspace(id: "work", name: "Work"),
        ]
        var root = task("root")
        root.workspaceID = "work"
        let url = try await file(
            tasks: [root, task("middle", parent: "root"), task("leaf", due: 0, parent: "middle")],
            workspaces: try JSONEncoder().encode(workspaces))

        let snapshot = try await read(url, .today)
        #expect(snapshot.workspaces == workspaces)
        #expect(snapshot.tasks.map(\.id) == ["leaf"])
        #expect(Set(snapshot.parents.keys) == ["middle", "root"])
        let work = WorkspaceScope(workspaces: snapshot.workspaces, projects: snapshot.projects, chosen: "work")
        #expect(work.tasks(snapshot.tasks, parents: snapshot.parents).map(\.id) == ["leaf"])
        let home = WorkspaceScope(workspaces: snapshot.workspaces, projects: snapshot.projects, chosen: "home")
        #expect(home.tasks(snapshot.tasks, parents: snapshot.parents).isEmpty)
    }

    @Test("A broad level keeps all visible parents and skips deleted or absent ones")
    func wideTree() async throws {
        var tasks: [TaskItem] = []
        for i in 0..<1_001 {
            let id = TaskID(rawValue: "parent-\(i)")
            tasks.append(task(id))
            tasks.append(task(TaskID(rawValue: "leaf-\(i)"), due: 0, parent: id))
        }
        let url = try await file(tasks: tasks) { db in
            try db.execute(sql: "UPDATE tasks SET deleted_at = 1 WHERE id = 'parent-0'")
        }
        let snapshot = try await read(url, .today)
        #expect(snapshot.parents.count == 1_000)
        #expect(snapshot.parents["parent-0"] == nil)
        #expect(snapshot.parents["parent-1000"]?.id == "parent-1000")
    }

    @Test(
        "A misleading first match cannot hide encrypted data outside the results",
        arguments: [
            "notes = 'enc:v1:invented'", #"location = '"enc:v2:invented"'"#,
        ])
    func hiddenCandidate(field: String) async throws {
        let url = try await file(tasks: [task("shown", "Banana"), task("other", "enc:v1 notes: plain")]) { db in
            try db.execute(sql: "UPDATE tasks SET \(field) WHERE id = 'other'")
        }
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url, .search("Banana")) }
    }

    @Test("A parent cycle and a missing parent end the walk")
    func brokenParents() async throws {
        let url = try await file(
            tasks: [task("a", due: 0, parent: "b"), task("b", parent: "a"), task("c", due: 0, parent: "gone")])
        #expect(try Set(await read(url, .today).parents.keys) == ["a", "b"])
    }

    @Test("Reading leaves the file's bytes as they are")
    func unchanged() async throws {
        let url = try await file(tasks: [task("inbox")])
        let before = try Data(contentsOf: url)
        _ = try await read(url)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test("A missing file is unavailable and is not created")
    func missing() async throws {
        let url = try TemporaryDatabase.makeURL()
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test("A file that is no database is unavailable")
    func noDatabase() async throws {
        let url = try TemporaryDatabase.makeURL()
        try Data(repeating: 0x5A, count: 4096).write(to: url)
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
    }

    @Test("Only the exact recorded user may read")
    func identity() async throws {
        let url = try await file()
        for wrong in ["", "user-2", "USER-1", "user-1 "] {
            await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url, user: wrong) }
        }
        let unverified = try await file(user: nil)
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(unverified) }
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(unverified, user: "") }
    }

    @Test(
        "An encrypted account, an encrypted value or a damaged value is unavailable",
        arguments: [
            "INSERT INTO sync_meta (key, value) VALUES ('requires_encrypted_sync', x'01')",
            "INSERT INTO sync_meta (key, value) VALUES ('requires_encrypted_sync', x'00')",
            "INSERT INTO sync_meta (key, value) VALUES ('open_encrypted_registers', x'01')",
            "UPDATE sync_meta SET value = 'user-1' WHERE key = 'account_user_id'",
            "UPDATE tasks SET title = 'enc:v1:invented'",
            "UPDATE tasks SET notes = 'enc:v12:invented'",
            #"UPDATE tasks SET location = '"enc:v1:invented"'"#,
            "UPDATE projects SET name = 'enc:v1:invented'",
            "UPDATE tasks SET deadline = 'broken'",
        ])
    func rejectedContents(sql: String) async throws {
        let url = try await file(
            tasks: [task("inbox")], projects: [Project(id: "p", name: "Garden", position: 1)],
            edit: { db in try db.execute(sql: sql) })
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
    }

    @Test("Text that only resembles an encrypted value is read")
    func plaintext() async throws {
        let url = try await file(tasks: [task("inbox", "enc:v1 notes: read them")])
        #expect(try await read(url).tasks.map(\.id) == ["inbox"])
    }

    @Test(
        "Malformed workspaces are unavailable, never an unfiltered account",
        arguments: [
            "", "null", "{}", #"[{"id":"w"}]"#, #"[{"id":"","name":"A","isDefault":true}]"#,
            #"[{"id":"w","name":"A","isDefault":true},{"id":"w","name":"B","isDefault":false}]"#,
        ])
    func malformedWorkspaces(json: String) async throws {
        let url = try await file(workspaces: Data(json.utf8))
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(url) }
    }

    @Test("An older schema is unavailable and not migrated; a newer one is named")
    func schema() async throws {
        let old = try TemporaryDatabase.makeURL()
        let queue = try DatabaseQueue(path: old.path)
        try SQLiteSchema.migrator(deviceID: { "test-device" }).migrate(queue, upTo: "v18")
        try await queue.write { db in
            try db.execute(sql: "INSERT INTO sync_meta (key, value) VALUES ('account_user_id', CAST('user-1' AS BLOB))")
        }
        try queue.close()
        let before = try Data(contentsOf: old)
        await #expect(throws: DatabaseUnavailable(.openFailed)) { try await read(old) }
        #expect(try Data(contentsOf: old) == before)

        let newer = try await file(edit: { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999')")
        })
        await #expect(throws: DatabaseUnavailable(.newerSchema)) { try await read(newer) }
        let indexed = try await file(edit: { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v999-index')")
        })
        #expect(try await read(indexed).tasks.isEmpty)
    }
}

extension ServerListSnapshotTests {
    @Test("The inactive server turns the day at its own day start")
    func dayBoundary() async throws {
        let url = try await file(tasks: [task("due", due: 0)])
        let store = try SQLiteLocalStore(fileURL: url)
        try await store.write { tx in
            try tx.writeFieldRegister(
                FieldRegister(
                    entity: EntityRef(kind: "user_prefs", id: "me"), field: "day_start",
                    value: Data(#""04:00""#.utf8), ts: 1, device: "test"))
        }
        try store.closeForUpgrade()
        let boundary = try #require(DayStart(minutes: 240).start(of: today, in: calendar))
        func at(_ now: Date) async throws -> ServerListSnapshot {
            try await ServerListSnapshot.read(
                fileURL: url, userID: Self.user, query: .today, now: now, calendar: calendar)
        }
        let early = try await at(boundary.addingTimeInterval(-1))
        #expect(early.tasks.isEmpty)
        #expect(early.nextDay == boundary)
        #expect(try await at(boundary).tasks.map(\.id) == ["due"])
    }

    @Test("A regular open records the user once and refuses a different user without rebinding")
    func ordinaryBinding() async throws {
        let url = try await file(user: nil, tasks: [task("existing")])
        let store = try SQLiteLocalStore(fileURL: url)
        try store.bindOrdinaryUser(Self.user)
        try store.bindOrdinaryUser(Self.user)
        #expect(throws: DatabaseUnavailable.self) { try store.bindOrdinaryUser("someone-else") }
        try store.closeForUpgrade()
        #expect(try await read(url).tasks.map(\.id) == ["existing"])
        await #expect(throws: DatabaseUnavailable.self) { try await read(url, user: "someone-else") }
    }
}
